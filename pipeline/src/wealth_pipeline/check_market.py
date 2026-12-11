"""Checks fetched Yahoo files in pipeline/out/ before anything is uploaded (build plan, step 5).

Run after the six-month download and before the load. Every check prints PASS or FAIL. A few
lines print values for a person to compare by hand: three payers' dividends against what the
companies announced, and two closes against the exchange's official close (design plan, Part G).

What to do about a failure: a universe ticker that split, or never has a close, comes out of
dbt/seeds/universe.csv, and the local files are deleted and fetched again. That's safe while
nothing is on the stage. So does a ticker whose closes are off a whole cent on two or more days:
Yahoo has divided its history by a split's ratio, as for a split after the window. One such day
is a quirk, such as a half-cent last trade, which staging rounds to the cent.
"""

from __future__ import annotations

import csv
import gzip
import io
from collections import defaultdict
from collections.abc import Sequence
from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal, InvalidOperation
from pathlib import Path

from wealth_pipeline import delivery, market

ETFS_AND_SHARE_CLASSES = ("SPY", "QQQ", "EFA", "AGG", "BRK-B")
# Three steady quarterly payers in the universe, for a person to check against their announcements.
DIVIDEND_PAYERS = ("JNJ", "KO", "PG")
# Two closes to compare with the official closing price the listing exchange publishes.
CLOSE_SPOT_CHECK = ("AAPL", "SPY")
WHOLE_CENT_TOLERANCE = Decimal("0.0001")
MAX_DAILY_MOVE = Decimal("0.40")


@dataclass
class Report:
    lines: list[str] = field(default_factory=list)
    failed: int = 0

    def check(self, passed: bool, what: str, detail: str = "") -> None:
        self.lines.append(f"{'PASS' if passed else 'FAIL'}: {what}{'' if passed or not detail else ': ' + detail}")
        self.failed += not passed

    def note(self, text: str) -> None:
        self.lines.append(f"CHECK BY HAND: {text}")


def _read_csv(path: Path) -> list[dict[str, str]]:
    with gzip.open(path, "rt", encoding="utf-8", newline="") as file:
        return list(csv.DictReader(io.StringIO(file.read())))


def _decimal(text: str) -> Decimal | None:
    try:
        return Decimal(text) if text else None
    except InvalidOperation:
        return None


def check(out_dir: Path, days: Sequence[date], tickers: Sequence[str]) -> Report:
    report = Report()
    universe = set(tickers)

    missing_days = [day for day in days if not delivery.is_written(out_dir, market.SOURCE, day)]
    report.check(
        not missing_days,
        f"each of the {len(days)} dates has its prices file, actions file and manifest",
        f"{len(missing_days)} dates are missing, such as {missing_days[:3]}",
    )
    days = [day for day in days if day not in missing_days]
    if not days:
        return report

    closes: dict[str, dict[date, Decimal]] = defaultdict(dict)
    incomplete, wrong_dates = [], []
    off_cent: dict[str, list[date]] = defaultdict(list)
    actions: dict[tuple[str, str, str], str] = {}
    for day in days:
        prices = _read_csv(out_dir / delivery.stage_path(market.SOURCE, "prices", day, market.VERSION, "csv.gz"))
        seen = {row["ticker"] for row in prices}
        if seen != universe or len(prices) != len(universe):
            incomplete.append(f"{day} ({len(seen & universe)} of {len(universe)})")
        for row in prices:
            if row["price_date"] != day.isoformat():
                wrong_dates.append(f"{row['ticker']} {row['price_date']} in {day}'s file")
            close = _decimal(row["close"])
            if close is None:
                incomplete.append(f"{row['ticker']} on {day} has no close")
                continue
            closes[row["ticker"]][day] = close
            if abs(close - close.quantize(Decimal("0.01"))) > WHOLE_CENT_TOLERANCE:
                off_cent[row["ticker"]].append(day)
        for row in _read_csv(out_dir / delivery.stage_path(market.SOURCE, "actions", day, market.VERSION, "csv.gz")):
            actions[(row["ticker"], row["action_date"], row["action_type"])] = row["value"]

    report.check(not incomplete, "every prices file has a close for every universe ticker", "; ".join(incomplete[:5]))
    report.check(not wrong_dates, "every price row's date is its file's date", "; ".join(wrong_dates[:5]))
    for ticker in ETFS_AND_SHARE_CLASSES:
        if ticker in universe:
            have = len(closes.get(ticker, {}))
            report.check(have == len(days), f"{ticker} has a close on all {len(days)} dates", f"it has {have}")
    repeated = {ticker: off for ticker, off in sorted(off_cent.items()) if len(off) >= 2}
    report.check(
        not repeated,
        "no ticker has closes off a whole cent on two or more days, as a history divided by a split would",
        ", ".join(f"{ticker} on {len(off)} days from {off[0]} to {off[-1]}" for ticker, off in repeated.items()),
    )
    for ticker, off in sorted(off_cent.items()):
        if len(off) == 1:
            report.note(f"{ticker}'s close on {off[0]} is off a whole cent, once; staging rounds it to the cent")

    big_moves = []
    for ticker, by_day in sorted(closes.items()):
        dated = [(day, by_day[day]) for day in days if day in by_day]
        for (_, before), (day, after) in zip(dated, dated[1:]):
            if before and abs(after / before - 1) > MAX_DAILY_MOVE:
                big_moves.append(f"{ticker} on {day}")
    report.check(not big_moves, "no close moves more than 40% in a day (Decision 8)", ", ".join(big_moves[:5]))

    splits = sorted(f"{ticker} on {when}" for ticker, when, kind in actions if kind == "SPLIT")
    report.check(
        not splits,
        "no universe ticker split in the window (Decision 8)",
        f"these split, so they come out of the universe: {', '.join(splits)}",
    )

    dividends = sum(1 for _, _, kind in actions if kind == "DIVIDEND")
    gains = sum(1 for _, _, kind in actions if kind == "CAPITAL_GAIN")
    report.check(dividends > 0, f"the window has dividends ({dividends}, plus {gains} fund capital gains)", "none found")
    for ticker in DIVIDEND_PAYERS:
        found = sorted((when, value) for (who, when, kind), value in actions.items() if who == ticker and kind == "DIVIDEND")
        listed = ", ".join(f"{when} {value}" for when, value in found) or "none"
        report.note(f"{ticker}'s ex-dividend dates and amounts match its announcements: {listed}")
    spot_day = days[-1]
    for ticker in CLOSE_SPOT_CHECK:
        if spot_day in closes.get(ticker, {}):
            report.note(
                f"{ticker}'s close on {spot_day}, {closes[ticker][spot_day]}, matches the official closing price "
                "the listing exchange published, to the cent"
            )
    return report
