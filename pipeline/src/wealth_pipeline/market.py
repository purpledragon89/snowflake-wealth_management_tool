"""Closing prices, dividends and splits from Yahoo Finance, through yfinance (design plan, Part G).

For each trading day, the fetcher writes two files under pipeline/out/, the same paths they
get on the batch stage:

- yahoo/prices/<date>/prices_<date>_v1.csv.gz: the date's open, high, low, close, adjusted
  close and volume for every universe ticker, exactly as yfinance returned them.
- yahoo/actions/<date>/actions_<date>_v1.csv.gz: every dividend, split and fund capital gain
  dated in the ten trading days through the date, so one Yahoo posts late is still seen
  before its pay date (Decision 3). Header-only when there are none.

The rules, in the order fetch() applies them:

1. Only trading days, by the holiday file. Anything else raises ValueError, and nothing is
   requested.
2. Only after the close plus two hours. Before that, fetch() returns NOT_CLOSED_YET and when
   to try again, without an error.
3. Each date once. A date whose files are in out_dir, or on the stage, isn't requested again,
   so a value Yahoo corrects later never changes a recorded close.
4. One download for all the dates still needed, with auto_adjust=False.
5. Only full days land, in date order. A day is full when every universe ticker has a close
   and a volume above zero; a ticker Yahoo returns empty, or a placeholder bar with no
   trading, makes the day incomplete. The fetch writes the full days before the first
   incomplete one, then stops with MarketDataNotReady, so no day is ever written with a
   ticker missing. A rate limit raises the same error. The flow retries (build plan, step
   11), and the retry resumes at the first day not yet delivered, because delivered days are
   skipped.

Logs give dates and counts, never prices.
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Iterable, Sequence
from dataclasses import dataclass
from datetime import UTC, date, datetime, timedelta
from enum import Enum
from pathlib import Path

import pandas as pd
import yfinance
from yfinance.exceptions import YFRateLimitError

from wealth_pipeline import delivery
from wealth_pipeline.trading_calendar import NEW_YORK, TradingCalendar

log = logging.getLogger(__name__)

SOURCE = "yahoo"
VERSION = 1
ACTIONS_WINDOW = 10
READY_AFTER_CLOSE = timedelta(hours=2)

PRICE_COLUMNS = ["ticker", "price_date", "open", "high", "low", "close", "adj_close", "volume"]
ACTION_COLUMNS = ["ticker", "action_date", "action_type", "value"]

# Yahoo's name for each number in the prices file.
PRICE_FIELDS = {
    "open": "Open",
    "high": "High",
    "low": "Low",
    "close": "Close",
    "adj_close": "Adj Close",
    "volume": "Volume",
}
# Yahoo's name for each action type in the actions file. Every ticker has dividends and splits.
ACTION_FIELDS = {"DIVIDEND": "Dividends", "SPLIT": "Stock Splits"}
# Only funds, such as the ETFs, have a capital gains column.
FUND_ACTION_FIELDS = {"CAPITAL_GAIN": "Capital Gains"}

# Every option is spelled out, so a changed default in a new yfinance release changes nothing.
# auto_adjust=False keeps Close as the traded price, not one adjusted for later dividends.
# repair=False keeps the values as Yahoo sent them; silver's 40% test catches bad ones.
# ignore_tz=True gives each row's date in the exchange's own time zone.
DOWNLOAD_OPTIONS = {
    "interval": "1d",
    "auto_adjust": False,
    "actions": True,
    "repair": False,
    "group_by": "ticker",
    "multi_level_index": True,
    "ignore_tz": True,
    "progress": False,
    "threads": True,
}

Download = Callable[..., pd.DataFrame]
# Given stage paths, returns the ones already on the batch stage (build plan, step 5).
StageLookup = Callable[[Sequence[str]], Iterable[str]]


class MarketDataNotReady(Exception):
    """Yahoo hasn't published every close yet, or rate-limited the request. Retry later.

    When a fetch stops at an incomplete day, stopped_at is that day and missing names its
    tickers with no close or no volume. The full days before it are written, and listed in
    written and files. A retry of the same dates resumes at stopped_at.
    """

    def __init__(
        self,
        message: str,
        *,
        stopped_at: date | None = None,
        missing: Sequence[str] = (),
        written: Sequence[date] = (),
        files: Sequence[delivery.DeliveredFile] = (),
    ) -> None:
        super().__init__(message)
        self.stopped_at = stopped_at
        self.missing = tuple(missing)
        self.written = tuple(written)
        self.files = tuple(files)


class YahooShapeError(Exception):
    """Yahoo's table isn't shaped as expected, probably because yfinance changed. Don't retry."""


class DeliveryConflict(Exception):
    """Only some of a date's files are on the stage. A person needs to look."""


class FetchStatus(Enum):
    FETCHED = "fetched"
    ALREADY_DELIVERED = "already_delivered"
    NOT_CLOSED_YET = "not_closed_yet"


@dataclass(frozen=True)
class FetchResult:
    status: FetchStatus
    fetched: tuple[date, ...] = ()
    already_delivered: tuple[date, ...] = ()
    files: tuple[delivery.DeliveredFile, ...] = ()
    ready_at: datetime | None = None


class MarketFetcher:
    def __init__(
        self,
        calendar: TradingCalendar,
        tickers: Iterable[str],
        out_dir: Path,
        *,
        download: Download | None = None,
        stage_lookup: StageLookup | None = None,
        now: Callable[[], datetime] | None = None,
    ) -> None:
        tickers = list(tickers)
        if not tickers:
            raise ValueError("the universe has no tickers")
        for ticker in tickers:
            if not ticker or ticker != ticker.strip().upper():
                raise ValueError(f"{ticker!r} isn't a ticker as Yahoo writes it, such as BRK-B")
        if len(set(tickers)) != len(tickers):
            raise ValueError("a ticker appears more than once in the universe")
        self._calendar = calendar
        self._tickers = sorted(tickers)
        self._out_dir = out_dir
        self._download = download
        self._stage_lookup = stage_lookup
        self._now = now or (lambda: datetime.now(UTC))

    def fetch(self, first_day: date, last_day: date | None = None) -> FetchResult:
        """Fetches and writes every trading day from first_day to last_day that isn't delivered yet.

        The flow passes the first history date through the business date. Delivered days cost
        no request, so each run picks up at the first day not yet delivered, with one download.
        """
        days = self._trading_days(first_day, last_day or first_day)

        ready_at = self._calendar.close_time(days[-1]) + READY_AFTER_CLOSE
        now = self._now()
        if now.tzinfo is None:
            raise ValueError("now() must return a time with a time zone")
        if now < ready_at:
            log.info("Yahoo %s: not closed yet; ready at %s", days[-1], ready_at.isoformat())
            return FetchResult(FetchStatus.NOT_CLOSED_YET, ready_at=ready_at)

        delivered, pending = self._split_delivered(days)
        if not pending:
            log.info("Yahoo %s to %s: already delivered", days[0], days[-1])
            return FetchResult(FetchStatus.ALREADY_DELIVERED, already_delivered=tuple(delivered))

        window_start = self._calendar.add_trading_days(pending[0], -(ACTIONS_WINDOW - 1))
        groups = _ticker_groups(self._request(window_start, pending[-1]), self._tickers)
        gap = _first_incomplete_day(groups, self._tickers, pending)
        full_days = pending if gap is None else pending[: pending.index(gap[0])]
        actions = _actions(groups, window_start, pending[-1])

        files: list[delivery.DeliveredFile] = []
        for day in full_days:
            files.extend(self._write_day(day, groups, actions))
        if gap is not None:
            day, missing = gap
            wrote = f"Wrote {full_days[0]} to {full_days[-1]}." if full_days else "Wrote nothing."
            raise MarketDataNotReady(
                f"Yahoo {day}: {len(missing)} of {len(self._tickers)} tickers have no close or no volume, "
                f"such as {', '.join(missing[:5])}. {wrote} The next fetch resumes at {day}.",
                stopped_at=day,
                missing=missing,
                written=full_days,
                files=files,
            )
        return FetchResult(
            FetchStatus.FETCHED,
            fetched=tuple(pending),
            already_delivered=tuple(delivered),
            files=tuple(files),
        )

    def _trading_days(self, first_day: date, last_day: date) -> list[date]:
        if first_day == last_day and not self._calendar.is_trading_day(first_day):
            raise ValueError(f"{first_day} isn't a trading day, so it has no market data")
        days = self._calendar.trading_days(first_day, last_day)
        if not days:
            raise ValueError(f"there are no trading days from {first_day} to {last_day}")
        return days

    def _stage_paths(self, day: date) -> list[str]:
        return [delivery.stage_path(SOURCE, entity, day, VERSION, "csv.gz") for entity in ("prices", "actions")]

    def _split_delivered(self, days: list[date]) -> tuple[list[date], list[date]]:
        """Splits days into those already delivered, locally or on the stage, and those still needed."""
        local = {day for day in days if delivery.is_written(self._out_dir, SOURCE, day)}
        on_stage: set[str] = set()
        to_look_up = [path for day in days if day not in local for path in self._stage_paths(day)]
        if self._stage_lookup is not None and to_look_up:
            on_stage = set(self._stage_lookup(to_look_up))

        delivered, pending = [], []
        for day in days:
            present = [path for path in self._stage_paths(day) if path in on_stage]
            if day in local or len(present) == len(self._stage_paths(day)):
                delivered.append(day)
            elif present:
                raise DeliveryConflict(
                    f"{day}: {present[0]} is on the stage, but not the date's other Yahoo file. Fetching "
                    "again could pair a new file with an old one, so check the stage and fix the date by hand."
                )
            else:
                pending.append(day)
        return delivered, pending

    def _request(self, start: date, last_day: date) -> pd.DataFrame:
        download = self._download or yfinance.download
        end = last_day + timedelta(days=1)  # yfinance's end date is excluded
        log.info("Yahoo: downloading %d tickers from %s to %s", len(self._tickers), start, last_day)
        try:
            frame = download(self._tickers, start=start.isoformat(), end=end.isoformat(), **DOWNLOAD_OPTIONS)
        except YFRateLimitError as error:
            raise MarketDataNotReady("Yahoo rate-limited the download") from error
        if frame is None or frame.empty:
            raise MarketDataNotReady(f"Yahoo returned no data from {start} to {last_day}")
        return frame

    def _write_day(
        self, day: date, groups: dict[str, pd.DataFrame], actions: list[tuple[date, str, str, str]]
    ) -> list[delivery.DeliveredFile]:
        price_rows = [
            [ticker, day.isoformat(), *(_text(column, groups[ticker].at[day, field]) for column, field in PRICE_FIELDS.items())]
            for ticker in self._tickers
        ]
        window_start = self._calendar.add_trading_days(day, -(ACTIONS_WINDOW - 1))
        action_rows = [
            [ticker, action_date.isoformat(), action_type, value]
            for action_date, ticker, action_type, value in actions
            if window_start <= action_date <= day
        ]

        files = []
        for entity, header, rows in (("prices", PRICE_COLUMNS, price_rows), ("actions", ACTION_COLUMNS, action_rows)):
            path = delivery.stage_path(SOURCE, entity, day, VERSION, "csv.gz")
            delivery.write_atomic(self._out_dir / path, delivery.csv_gz_bytes(header, rows))
            files.append(delivery.DeliveredFile(path, entity, day, VERSION, len(rows)))
        delivery.write_manifest(self._out_dir, delivery.Manifest(SOURCE, day, tuple(files)))
        log.info("Yahoo %s: wrote %d prices and %d actions", day, len(price_rows), len(action_rows))
        return files


def _ticker_groups(frame: pd.DataFrame, tickers: Sequence[str]) -> dict[str, pd.DataFrame]:
    """Yahoo's wide table as one table per universe ticker that has any closes, indexed by date.

    Tickers outside the universe are dropped. A ticker with no closes at all is left out, and
    _first_incomplete_day reports it as missing.
    """
    columns = frame.columns
    if not isinstance(columns, pd.MultiIndex) or columns.nlevels != 2:
        raise YahooShapeError("expected one column group per ticker, as group_by='ticker' gives")
    names = list(columns.names)
    if names == ["Price", "Ticker"]:
        frame = frame.swaplevel(axis=1)
    elif names != ["Ticker", "Price"]:
        raise YahooShapeError(f"expected the column levels Ticker and Price, found {names}")

    index = frame.index
    if not isinstance(index, pd.DatetimeIndex):
        raise YahooShapeError(f"expected dates as the table's index, found {type(index).__name__}")
    if index.tz is not None:
        index = index.tz_convert(NEW_YORK)
    days = [timestamp.date() for timestamp in index]
    if len(set(days)) != len(days):
        raise YahooShapeError("a date appears more than once in Yahoo's table")
    frame = frame.set_axis(pd.Index(days), axis=0)

    present = set(frame.columns.get_level_values(0))
    groups = {}
    for ticker in tickers:
        if ticker not in present:
            continue
        table = frame[ticker]
        if "Close" not in table.columns or not table["Close"].notna().any():
            continue
        needed = [*PRICE_FIELDS.values(), *ACTION_FIELDS.values()]
        missing = [field for field in needed if field not in table.columns]
        if missing:
            raise YahooShapeError(
                f"{ticker} has closes but no {missing} columns. "
                "Check that auto_adjust=False and actions=True are passed."
            )
        groups[ticker] = table
    return groups


def _first_incomplete_day(
    groups: dict[str, pd.DataFrame], tickers: Sequence[str], days: Sequence[date]
) -> tuple[date, list[str]] | None:
    """The first day on which a universe ticker has no close or no volume, with those tickers."""
    for day in days:
        missing = [ticker for ticker in tickers if not _has_bar(groups.get(ticker), day)]
        if missing:
            return day, missing
    return None


def _has_bar(table: pd.DataFrame | None, day: date) -> bool:
    """True if the ticker traded that day: a close, and a volume above zero.

    yfinance leaves a ticker it couldn't download as empty columns, and Yahoo sometimes shows
    a placeholder bar with no volume for a day it hasn't finished. Neither counts.
    """
    if table is None or day not in table.index:
        return False
    close, volume = table.at[day, "Close"], table.at[day, "Volume"]
    return not pd.isna(close) and not pd.isna(volume) and float(volume) > 0


def _actions(groups: dict[str, pd.DataFrame], first: date, last: date) -> list[tuple[date, str, str, str]]:
    """Every dividend, split and capital gain from first to last, sorted by date, ticker and type."""
    found = []
    for ticker, table in groups.items():
        fields = {**ACTION_FIELDS, **{k: v for k, v in FUND_ACTION_FIELDS.items() if v in table.columns}}
        for action_type, field in fields.items():
            for day, value in table[field].items():
                if first <= day <= last and not pd.isna(value) and value != 0:
                    found.append((day, ticker, action_type, repr(float(value))))
    return sorted(found)


def _text(column: str, value: object) -> str:
    """A number as yfinance gave it, in full. Volume is a whole number. A missing value is empty."""
    if pd.isna(value):
        return ""
    number = float(value)
    if column == "volume" and number.is_integer():
        return str(int(number))
    return repr(number)
