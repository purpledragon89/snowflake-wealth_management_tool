"""The Yahoo fetcher, with yfinance replaced by a stub that returns made-up prices in yfinance's shape.

No price in this file is real (design plan, Decision 7). The holiday file is the real one.
"""

import csv
import gzip
from datetime import UTC, date, datetime, timedelta
from zoneinfo import ZoneInfo

import pandas as pd
import pytest
import yfinance
from yfinance.exceptions import YFRateLimitError

from wealth_pipeline import delivery
from wealth_pipeline.market import (
    ACTION_COLUMNS,
    PRICE_COLUMNS,
    DeliveryConflict,
    FetchStatus,
    MarketDataNotReady,
    MarketFetcher,
    YahooShapeError,
)
from wealth_pipeline.trading_calendar import CalendarNotCovered

NEW_YORK = ZoneInfo("America/New_York")
UNIVERSE = ["AAPL", "BRK-B", "JNJ"]
DAY = date(2026, 12, 7)  # a Monday
DAY_WINDOW_START = date(2026, 11, 23)  # nine trading days earlier, skipping Thanksgiving
MORNING_AFTER = datetime(2026, 12, 8, 14, 0, tzinfo=UTC)  # 07:00 Mountain
YAHOO_FIELDS = ["Open", "High", "Low", "Close", "Adj Close", "Volume", "Dividends", "Stock Splits"]


def yahoo_table(days, tickers, *, dividends=(), splits=(), missing=(), closes=(), fields=YAHOO_FIELDS):
    """A table shaped like yf.download(..., group_by="ticker", actions=True, auto_adjust=False).

    dividends, splits and closes are (ticker, date, value) triples; a close given replaces the
    made-up one. missing is (ticker, date) pairs whose row is all NaN, as yfinance leaves a day
    it has no bar for.
    """
    dividends = {(ticker, day): value for ticker, day, value in dividends}
    splits = {(ticker, day): value for ticker, day, value in splits}
    closes = {(ticker, day): value for ticker, day, value in closes}
    data = {}
    for t, ticker in enumerate(tickers):
        for d, day in enumerate(days):
            close = closes.get((ticker, day), 100.17999267578125 + 10 * t + 0.25 * d)
            row = {
                "Open": close - 1.0,
                "High": close + 1.5,
                "Low": close - 2.0,
                "Close": close,
                "Adj Close": close - 0.76000213623047,
                "Volume": float(41_235_812 + 1_000 * t + d),
                "Dividends": dividends.get((ticker, day), 0.0),
                "Stock Splits": splits.get((ticker, day), 0.0),
            }
            for field in fields:
                value = float("nan") if (ticker, day) in missing else row[field]
                data.setdefault((ticker, field), []).append(value)
    index = pd.DatetimeIndex([pd.Timestamp(day) for day in days], name="Date")
    columns = pd.MultiIndex.from_tuples(list(data), names=["Ticker", "Price"])
    return pd.DataFrame(list(zip(*data.values())), index=index, columns=columns)


def window_days(calendar, first_day, last_day=None):
    """The trading days a fetch of first_day to last_day downloads."""
    return calendar.trading_days(calendar.add_trading_days(first_day, -9), last_day or first_day)


class StubDownload:
    def __init__(self, table=None, error=None):
        self.table = table
        self.error = error
        self.calls = []

    def __call__(self, tickers, **options):
        self.calls.append({"tickers": list(tickers), **options})
        if self.error is not None:
            raise self.error
        return self.table.copy()


def fetcher(calendar, out_dir, stub, *, tickers=UNIVERSE, now=MORNING_AFTER, stage_lookup=None):
    return MarketFetcher(calendar, tickers, out_dir, download=stub, stage_lookup=stage_lookup, now=lambda: now)


def read_rows(path):
    with gzip.open(path, "rt", encoding="utf-8", newline="") as file:
        return list(csv.reader(file))


def prices_file(out_dir, day=DAY):
    return out_dir / delivery.stage_path("yahoo", "prices", day, 1, "csv.gz")


def actions_file(out_dir, day=DAY):
    return out_dir / delivery.stage_path("yahoo", "actions", day, 1, "csv.gz")


def all_files(out_dir):
    if not out_dir.exists():
        return {}
    return {path.relative_to(out_dir): path.read_bytes() for path in sorted(out_dir.rglob("*")) if path.is_file()}


# What is requested


def test_one_download_with_auto_adjust_off_and_actions_on(calendar, tmp_path):
    stub = StubDownload(yahoo_table(window_days(calendar, DAY), UNIVERSE))
    fetcher(calendar, tmp_path, stub).fetch(DAY)

    assert len(stub.calls) == 1
    call = stub.calls[0]
    assert call["auto_adjust"] is False
    assert call["actions"] is True
    assert call["repair"] is False
    assert call["group_by"] == "ticker"
    assert call["interval"] == "1d"
    assert call["progress"] is False
    assert call["start"] == DAY_WINDOW_START.isoformat()
    assert call["end"] == "2026-12-08"  # yfinance excludes the end date
    assert sorted(call["tickers"]) == UNIVERSE


def test_the_default_download_is_yfinance(calendar, tmp_path, monkeypatch):
    stub = StubDownload(yahoo_table(window_days(calendar, DAY), UNIVERSE))
    monkeypatch.setattr(yfinance, "download", stub)
    MarketFetcher(calendar, UNIVERSE, tmp_path, now=lambda: MORNING_AFTER).fetch(DAY)
    assert len(stub.calls) == 1


# The prices file


def test_prices_file_has_one_row_per_universe_ticker_for_the_date_only(calendar, tmp_path):
    table = yahoo_table(window_days(calendar, DAY), [*UNIVERSE, "ZZZZ"])
    result = fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)

    assert result.status is FetchStatus.FETCHED
    assert result.fetched == (DAY,)
    rows = read_rows(prices_file(tmp_path))
    assert rows[0] == PRICE_COLUMNS
    assert [row[0] for row in rows[1:]] == UNIVERSE  # sorted, the extra ticker dropped, BRK-B kept
    assert {row[1] for row in rows[1:]} == {"2026-12-07"}


def test_numbers_are_written_in_full_and_a_missing_value_is_empty(calendar, tmp_path):
    days = window_days(calendar, DAY)
    table = yahoo_table(days, UNIVERSE)
    table.loc[pd.Timestamp(DAY), ("AAPL", "Close")] = 231.17999267578125
    table.loc[pd.Timestamp(DAY), ("AAPL", "Open")] = float("nan")
    fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)

    aapl = dict(zip(PRICE_COLUMNS, read_rows(prices_file(tmp_path))[1]))
    assert aapl["close"] == "231.17999267578125"
    assert aapl["open"] == ""
    assert aapl["volume"] == str(41_235_812 + len(days) - 1)
    jnj = dict(zip(PRICE_COLUMNS, read_rows(prices_file(tmp_path))[3]))
    assert float(jnj["adj_close"]) == table.loc[pd.Timestamp(DAY), ("JNJ", "Adj Close")]


# The actions file


def test_actions_file_holds_the_ten_day_window_for_universe_tickers(calendar, tmp_path):
    days = [date(2026, 11, 20), *window_days(calendar, DAY)]
    table = yahoo_table(
        days,
        [*UNIVERSE, "ZZZZ"],
        dividends=[
            ("AAPL", date(2026, 11, 20), 0.26),  # the day before the window
            ("JNJ", DAY_WINDOW_START, 1.3),  # the window's first day
            ("AAPL", DAY, 0.26),
            ("ZZZZ", DAY, 9.0),  # not in the universe
        ],
        splits=[("BRK-B", date(2026, 12, 2), 2.0)],
    )
    result = fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)

    assert read_rows(actions_file(tmp_path)) == [
        ACTION_COLUMNS,
        ["JNJ", "2026-11-23", "DIVIDEND", "1.3"],
        ["BRK-B", "2026-12-02", "SPLIT", "2.0"],
        ["AAPL", "2026-12-07", "DIVIDEND", "0.26"],
    ]
    assert {file.entity: file.rows for file in result.files} == {"prices": 3, "actions": 3}


def test_a_funds_capital_gains_are_actions_too(calendar, tmp_path):
    # Yahoo gives a fund, such as SPY, a Capital Gains column that stocks don't have.
    table = yahoo_table(window_days(calendar, DAY), ["AAPL", "SPY"])
    table[("SPY", "Capital Gains")] = 0.0
    table.loc[pd.Timestamp(DAY), ("SPY", "Capital Gains")] = 0.12
    fetcher(calendar, tmp_path, StubDownload(table), tickers=["AAPL", "SPY"]).fetch(DAY)
    assert read_rows(actions_file(tmp_path))[1:] == [["SPY", "2026-12-07", "CAPITAL_GAIN", "0.12"]]


def test_whole_number_volumes_are_written_as_integers(calendar, tmp_path):
    # Yahoo's volumes arrive as int64 when no row is empty.
    table = yahoo_table(window_days(calendar, DAY), UNIVERSE)
    for ticker in UNIVERSE:
        table[(ticker, "Volume")] = table[(ticker, "Volume")].astype("int64")
    fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)
    volumes = [row[-1] for row in read_rows(prices_file(tmp_path))[1:]]
    assert all(volume.isdigit() for volume in volumes)


def test_actions_file_is_header_only_without_actions(calendar, tmp_path):
    fetcher(calendar, tmp_path, StubDownload(yahoo_table(window_days(calendar, DAY), UNIVERSE))).fetch(DAY)
    assert read_rows(actions_file(tmp_path)) == [ACTION_COLUMNS]


# Byte-identical files and the manifest


def test_the_same_table_gives_byte_identical_files(calendar, tmp_path):
    table = yahoo_table(window_days(calendar, DAY), UNIVERSE, dividends=[("JNJ", DAY, 1.3)])
    fetcher(calendar, tmp_path / "one", StubDownload(table)).fetch(DAY)
    fetcher(calendar, tmp_path / "two", StubDownload(table)).fetch(DAY)

    one, two = all_files(tmp_path / "one"), all_files(tmp_path / "two")
    assert len(one) == 3  # prices, actions and the manifest
    assert one == two


def test_time_zone_and_column_order_dont_change_the_files(calendar, tmp_path):
    table = yahoo_table(window_days(calendar, DAY), UNIVERSE, dividends=[("JNJ", DAY, 1.3)])
    in_new_york = table.copy()
    in_new_york.index = in_new_york.index.tz_localize(NEW_YORK)
    in_utc = in_new_york.copy()
    in_utc.index = in_utc.index.tz_convert(UTC)
    by_column = table.swaplevel(axis=1)  # the shape group_by="column" gives

    variants = {"naive": table, "new_york": in_new_york, "utc": in_utc, "by_column": by_column}
    for name, variant in variants.items():
        fetcher(calendar, tmp_path / name, StubDownload(variant)).fetch(DAY)
    expected = all_files(tmp_path / "naive")
    for name in variants:
        assert all_files(tmp_path / name) == expected, name


def test_manifest_row_counts_equal_the_rows_written(calendar, tmp_path):
    table = yahoo_table(window_days(calendar, DAY), UNIVERSE, dividends=[("JNJ", DAY, 1.3)])
    fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)

    manifest = delivery.read_manifest(tmp_path, "yahoo", DAY)
    assert [file.entity for file in manifest.files] == ["prices", "actions"]
    for file in manifest.files:
        assert file.business_date == DAY
        assert file.version == 1
        assert file.rows == len(read_rows(tmp_path / file.stage_path)) - 1


# Which dates are fetched


@pytest.mark.parametrize("day", [date(2026, 11, 26), date(2026, 12, 5), date(2026, 12, 6)])
def test_a_holiday_or_weekend_is_never_requested(calendar, tmp_path, day):
    stub = StubDownload(yahoo_table(window_days(calendar, DAY), UNIVERSE))
    with pytest.raises(ValueError, match="isn't a trading day"):
        fetcher(calendar, tmp_path, stub).fetch(day)
    assert stub.calls == []


def test_a_range_with_no_trading_days_raises(calendar, tmp_path):
    stub = StubDownload()
    with pytest.raises(ValueError, match="no trading days"):
        fetcher(calendar, tmp_path, stub).fetch(date(2026, 12, 5), date(2026, 12, 6))
    assert stub.calls == []


def test_a_year_the_holiday_file_doesnt_cover_raises(calendar, tmp_path):
    with pytest.raises(CalendarNotCovered):
        fetcher(calendar, tmp_path, StubDownload()).fetch(date(2029, 1, 3))


@pytest.mark.parametrize(
    ("day", "ready_at"),
    [
        (DAY, datetime(2026, 12, 7, 18, 0, tzinfo=NEW_YORK)),  # 4:00 p.m. close
        (date(2026, 11, 27), datetime(2026, 11, 27, 15, 0, tzinfo=NEW_YORK)),  # 1:00 p.m. early close
    ],
)
def test_a_day_isnt_requested_until_two_hours_after_its_close(calendar, tmp_path, day, ready_at):
    table = yahoo_table(window_days(calendar, day), UNIVERSE)
    stub = StubDownload(table)
    one_minute_early = ready_at - timedelta(minutes=1)

    result = fetcher(calendar, tmp_path, stub, now=one_minute_early).fetch(day)
    assert result.status is FetchStatus.NOT_CLOSED_YET
    assert result.ready_at == ready_at
    assert stub.calls == []
    assert all_files(tmp_path) == {}

    result = fetcher(calendar, tmp_path, stub, now=ready_at).fetch(day)
    assert result.status is FetchStatus.FETCHED


def test_a_clock_without_a_time_zone_is_rejected(calendar, tmp_path):
    with pytest.raises(ValueError, match="time zone"):
        fetcher(calendar, tmp_path, StubDownload(), now=datetime(2026, 12, 8, 7, 0)).fetch(DAY)


# Each date once


def test_a_date_already_in_out_dir_isnt_requested_again(calendar, tmp_path):
    fetcher(calendar, tmp_path, StubDownload(yahoo_table(window_days(calendar, DAY), UNIVERSE))).fetch(DAY)
    before = all_files(tmp_path)

    stub = StubDownload(error=AssertionError("requested again"))
    result = fetcher(calendar, tmp_path, stub).fetch(DAY)
    assert result.status is FetchStatus.ALREADY_DELIVERED
    assert result.already_delivered == (DAY,)
    assert stub.calls == []
    assert all_files(tmp_path) == before


def test_a_date_already_on_the_stage_isnt_requested_again(calendar, tmp_path):
    looked_up = []

    def on_stage(paths):
        looked_up.extend(paths)
        return paths

    stub = StubDownload(error=AssertionError("requested again"))
    result = fetcher(calendar, tmp_path, stub, stage_lookup=on_stage).fetch(DAY)
    assert result.status is FetchStatus.ALREADY_DELIVERED
    assert stub.calls == []
    assert looked_up == [
        "yahoo/prices/2026-12-07/prices_2026-12-07_v1.csv.gz",
        "yahoo/actions/2026-12-07/actions_2026-12-07_v1.csv.gz",
    ]
    assert all_files(tmp_path) == {}


def test_a_date_with_only_one_file_on_the_stage_stops(calendar, tmp_path):
    stub = StubDownload(yahoo_table(window_days(calendar, DAY), UNIVERSE))
    only_prices = lambda paths: [path for path in paths if "/prices/" in path]  # noqa: E731
    with pytest.raises(DeliveryConflict):
        fetcher(calendar, tmp_path, stub, stage_lookup=only_prices).fetch(DAY)
    assert stub.calls == []


def test_files_without_a_manifest_are_fetched_again(calendar, tmp_path):
    delivery.write_atomic(prices_file(tmp_path), b"left by a run that stopped partway")
    stub = StubDownload(yahoo_table(window_days(calendar, DAY), UNIVERSE))
    result = fetcher(calendar, tmp_path, stub).fetch(DAY)
    assert result.status is FetchStatus.FETCHED
    assert len(read_rows(prices_file(tmp_path))) == 4


def test_a_range_writes_each_day_and_skips_delivered_days(calendar, tmp_path):
    delivered = date(2026, 12, 2)
    fetcher(calendar, tmp_path, StubDownload(yahoo_table(window_days(calendar, delivered), UNIVERSE))).fetch(delivered)

    first, last = date(2026, 11, 30), date(2026, 12, 4)
    table = yahoo_table(
        window_days(calendar, first, last),
        UNIVERSE,
        dividends=[("JNJ", date(2026, 11, 16), 1.3)],  # in 11-30's window, not in 12-01's
    )
    stub = StubDownload(table)
    result = fetcher(calendar, tmp_path, stub).fetch(first, last)

    assert len(stub.calls) == 1
    assert stub.calls[0]["start"] == "2026-11-16"
    assert stub.calls[0]["end"] == "2026-12-05"
    assert result.fetched == (date(2026, 11, 30), date(2026, 12, 1), date(2026, 12, 3), date(2026, 12, 4))
    assert result.already_delivered == (delivered,)
    for day in result.fetched:
        assert {row[1] for row in read_rows(prices_file(tmp_path, day))[1:]} == {day.isoformat()}
    assert len(read_rows(actions_file(tmp_path, date(2026, 11, 30)))) == 2
    assert len(read_rows(actions_file(tmp_path, date(2026, 12, 1)))) == 1


def test_the_backfill_writes_all_126_days_from_one_download(calendar, tmp_path):
    first, last = date(2026, 3, 9), date(2026, 9, 4)
    stub = StubDownload(yahoo_table(window_days(calendar, first, last), UNIVERSE))
    result = fetcher(calendar, tmp_path, stub).fetch(first, last)

    assert len(stub.calls) == 1
    assert stub.calls[0]["start"] == "2026-02-24"  # nine trading days earlier
    assert len(result.fetched) == 126
    assert len(result.files) == 252
    assert len(list((tmp_path / "manifests" / "yahoo").iterdir())) == 126


# Only complete responses land


def test_a_missing_close_raises_a_retryable_error_and_writes_nothing(calendar, tmp_path):
    table = yahoo_table(window_days(calendar, DAY), UNIVERSE, missing=[("JNJ", DAY)])
    with pytest.raises(MarketDataNotReady, match="2026-12-07: 1 of 3 tickers") as raised:
        fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)
    assert raised.value.stopped_at == DAY
    assert raised.value.missing == ("JNJ",)
    assert raised.value.written == ()
    assert all_files(tmp_path) == {}


def test_a_ticker_missing_from_the_table_counts_as_missing(calendar, tmp_path):
    table = yahoo_table(window_days(calendar, DAY), ["AAPL", "JNJ"])
    with pytest.raises(MarketDataNotReady) as raised:
        fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)
    assert raised.value.missing == ("BRK-B",)
    assert all_files(tmp_path) == {}


def test_a_ticker_yahoo_returned_empty_counts_as_missing(calendar, tmp_path):
    # yfinance's shape for a ticker it couldn't download, as the probe saw it: six empty
    # columns, with no Dividends or Stock Splits.
    days = window_days(calendar, DAY)
    table = yahoo_table(days, UNIVERSE, missing=[("BRK-B", day) for day in days])
    table = table.drop(columns=[("BRK-B", "Dividends"), ("BRK-B", "Stock Splits")])
    with pytest.raises(MarketDataNotReady) as raised:
        fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)
    assert raised.value.missing == ("BRK-B",)
    assert all_files(tmp_path) == {}


@pytest.mark.parametrize("volume", [0.0, float("nan")])
def test_a_bar_with_no_volume_counts_as_missing(calendar, tmp_path, volume):
    table = yahoo_table(window_days(calendar, DAY), UNIVERSE)
    table.loc[pd.Timestamp(DAY), ("AAPL", "Volume")] = volume
    with pytest.raises(MarketDataNotReady) as raised:
        fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)
    assert raised.value.missing == ("AAPL",)
    assert all_files(tmp_path) == {}


def test_a_range_stops_at_the_first_incomplete_day_and_the_next_fetch_resumes_there(calendar, tmp_path):
    first, last = date(2026, 11, 30), date(2026, 12, 4)
    gap = date(2026, 12, 2)
    days = window_days(calendar, first, last)
    with_gap = yahoo_table(days, UNIVERSE, missing=[("JNJ", gap), ("BRK-B", gap)])
    with pytest.raises(MarketDataNotReady, match="resumes at 2026-12-02") as raised:
        fetcher(calendar, tmp_path, StubDownload(with_gap)).fetch(first, last)

    full_days = (date(2026, 11, 30), date(2026, 12, 1))
    assert raised.value.stopped_at == gap
    assert raised.value.missing == ("BRK-B", "JNJ")
    assert raised.value.written == full_days
    assert len(raised.value.files) == 4
    written = sorted(path.stem for path in (tmp_path / "manifests" / "yahoo").iterdir())
    assert written == ["2026-11-30", "2026-12-01"]  # 12-03 and 12-04 are full, but come after the gap

    stub = StubDownload(yahoo_table(days, UNIVERSE))
    result = fetcher(calendar, tmp_path, stub).fetch(first, last)
    assert stub.calls[0]["start"] == "2026-11-18"  # nine trading days before the gap
    assert result.already_delivered == full_days
    assert result.fetched == (gap, date(2026, 12, 3), date(2026, 12, 4))


def test_a_missing_close_on_an_earlier_window_day_is_fine(calendar, tmp_path):
    table = yahoo_table(window_days(calendar, DAY), UNIVERSE, missing=[("JNJ", date(2026, 11, 30))])
    result = fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)
    assert result.status is FetchStatus.FETCHED


def test_an_empty_response_raises_a_retryable_error(calendar, tmp_path):
    with pytest.raises(MarketDataNotReady, match="no data"):
        fetcher(calendar, tmp_path, StubDownload(pd.DataFrame())).fetch(DAY)
    assert all_files(tmp_path) == {}


def test_a_rate_limit_raises_a_retryable_error(calendar, tmp_path):
    with pytest.raises(MarketDataNotReady, match="rate-limited"):
        fetcher(calendar, tmp_path, StubDownload(error=YFRateLimitError())).fetch(DAY)
    assert all_files(tmp_path) == {}


def test_other_download_errors_pass_through(calendar, tmp_path):
    with pytest.raises(ConnectionError):
        fetcher(calendar, tmp_path, StubDownload(error=ConnectionError("offline"))).fetch(DAY)


# A table shaped differently stops the fetch without a retry


def test_a_table_without_ticker_groups_raises(calendar, tmp_path):
    flat = yahoo_table(window_days(calendar, DAY), ["AAPL"]).droplevel(0, axis=1)
    with pytest.raises(YahooShapeError, match="column group"):
        fetcher(calendar, tmp_path, StubDownload(flat), tickers=["AAPL"]).fetch(DAY)


def test_a_table_without_adj_close_raises(calendar, tmp_path):
    fields = [field for field in YAHOO_FIELDS if field != "Adj Close"]
    table = yahoo_table(window_days(calendar, DAY), UNIVERSE, fields=fields)
    with pytest.raises(YahooShapeError, match="auto_adjust=False"):
        fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)
    assert all_files(tmp_path) == {}


def test_a_table_without_dates_as_its_index_raises(calendar, tmp_path):
    table = yahoo_table(window_days(calendar, DAY), UNIVERSE).reset_index(drop=True)
    with pytest.raises(YahooShapeError, match="dates"):
        fetcher(calendar, tmp_path, StubDownload(table)).fetch(DAY)


# The universe


@pytest.mark.parametrize(
    ("tickers", "message"),
    [([], "no tickers"), (["AAPL", "aapl"], "as Yahoo writes it"), (["AAPL", "AAPL"], "more than once")],
)
def test_the_universe_is_checked(calendar, tmp_path, tickers, message):
    with pytest.raises(ValueError, match=message):
        MarketFetcher(calendar, tickers, tmp_path)
