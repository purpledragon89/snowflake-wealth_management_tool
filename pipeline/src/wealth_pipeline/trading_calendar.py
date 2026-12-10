"""NYSE trading days and closing times, from the holiday file in the repo.

dbt/seeds/market_holidays.csv lists every full-day closure and early close the NYSE has
announced. A weekday that the file doesn't mark CLOSED is a trading day. A date in a year
the file doesn't cover raises CalendarNotCovered, so a missing year can never make its
holidays look like trading days (design plan, Decision 9).

Named trading_calendar, not calendar, so it can never shadow the standard library's
calendar module, which pandas and yfinance import.
"""

from __future__ import annotations

import csv
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

NEW_YORK = ZoneInfo("America/New_York")
REGULAR_CLOSE = time(16, 0)
CLOSED = "CLOSED"
EARLY_CLOSE = "EARLY_CLOSE"
COLUMNS = ["market_date", "status", "close_time_et", "name", "source"]


class CalendarNotCovered(ValueError):
    """The date falls in a year the holiday file doesn't cover."""


class HolidayFileError(ValueError):
    """The holiday file breaks one of its rules."""


@dataclass(frozen=True)
class MarketHoliday:
    market_date: date
    status: str
    close_time_et: time | None
    name: str


def read_holidays(path: Path) -> list[MarketHoliday]:
    """Reads the holiday file, checking each row as it goes."""
    with path.open(newline="", encoding="utf-8") as file:
        reader = csv.DictReader(file)
        if reader.fieldnames != COLUMNS:
            raise HolidayFileError(f"{path.name}: expected the columns {COLUMNS}, found {reader.fieldnames}")
        return [_parse_row(row, f"{path.name}, line {line}") for line, row in enumerate(reader, start=2)]


def _parse_row(row: dict[str, str | None], where: str) -> MarketHoliday:
    if None in row or any(value is None for value in row.values()):
        raise HolidayFileError(f"{where}: expected {len(COLUMNS)} columns")
    try:
        market_date = date.fromisoformat(row["market_date"])
    except ValueError as error:
        raise HolidayFileError(f"{where}: {row['market_date']!r} isn't a date like 2026-11-26") from error
    if market_date.weekday() >= 5:
        raise HolidayFileError(f"{where}: {market_date} is a weekend day, which is never a trading day anyway")

    status, close_text = row["status"], row["close_time_et"]
    if status == CLOSED:
        if close_text:
            raise HolidayFileError(f"{where}: a CLOSED day has no close time")
        close_time_et = None
    elif status == EARLY_CLOSE:
        try:
            close_time_et = time.fromisoformat(close_text)
        except ValueError as error:
            raise HolidayFileError(f"{where}: an early close needs a close time like 13:00") from error
        if close_time_et.tzinfo is not None:
            raise HolidayFileError(f"{where}: close time must not include a timezone")
        if close_time_et >= REGULAR_CLOSE:
            raise HolidayFileError(f"{where}: an early close must be before 16:00")
    else:
        raise HolidayFileError(f"{where}: the status must be {CLOSED} or {EARLY_CLOSE}, not {status!r}")

    return MarketHoliday(market_date, status, close_time_et, row["name"])


class TradingCalendar:
    def __init__(self, holidays: list[MarketHoliday]) -> None:
        if not holidays:
            raise HolidayFileError("the holiday file has no rows")
        by_date: dict[date, MarketHoliday] = {}
        for holiday in holidays:
            if holiday.market_date in by_date:
                raise HolidayFileError(f"{holiday.market_date} appears more than once")
            by_date[holiday.market_date] = holiday
        years = sorted({day.year for day in by_date})
        if years != list(range(years[0], years[-1] + 1)):
            raise HolidayFileError(f"the holiday file skips a year: it has {years}")
        self._holidays = by_date
        self.first_year = years[0]
        self.last_year = years[-1]

    @classmethod
    def from_file(cls, path: Path) -> TradingCalendar:
        return cls(read_holidays(path))

    def is_trading_day(self, day: date) -> bool:
        self._require_covered(day)
        if day.weekday() >= 5:
            return False
        holiday = self._holidays.get(day)
        return holiday is None or holiday.status != CLOSED

    def close_time(self, day: date) -> datetime:
        """When the day's session closes, in New York time: 4:00 p.m., or earlier on an early close."""
        if not self.is_trading_day(day):
            raise ValueError(f"{day} isn't a trading day, so it has no close")
        holiday = self._holidays.get(day)
        close = holiday.close_time_et if holiday is not None and holiday.close_time_et else REGULAR_CLOSE
        return datetime.combine(day, close, tzinfo=NEW_YORK)

    def trading_days(self, start: date, end: date) -> list[date]:
        """Every trading day from start to end, both included."""
        if end < start:
            raise ValueError(f"the end, {end}, is before the start, {start}")
        self._require_covered(start)
        self._require_covered(end)
        return [day for day in _dates(start, end) if self.is_trading_day(day)]

    def window(self, first_day: date, count: int) -> list[date]:
        """count trading days, starting with first_day, which must be a trading day."""
        if count < 1:
            raise ValueError("a window holds at least one trading day")
        return self.trading_days(first_day, self.add_trading_days(first_day, count - 1))

    def add_trading_days(self, day: date, count: int) -> date:
        """The trading day count trading days after day, or before it when count is negative.

        day must be a trading day. For example, a dividend's pay date is
        add_trading_days(ex_dividend_date, 10) (design plan, Decision 3).
        """
        if not self.is_trading_day(day):
            raise ValueError(f"{day} isn't a trading day")
        step = timedelta(days=1 if count >= 0 else -1)
        remaining = abs(count)
        while remaining:
            day += step
            if self.is_trading_day(day):
                remaining -= 1
        return day

    def next_trading_day(self, day: date) -> date:
        """The first trading day after day, which can be any date."""
        day += timedelta(days=1)
        while not self.is_trading_day(day):
            day += timedelta(days=1)
        return day

    def previous_trading_day(self, day: date) -> date:
        """The last trading day before day, which can be any date."""
        day -= timedelta(days=1)
        while not self.is_trading_day(day):
            day -= timedelta(days=1)
        return day

    def _require_covered(self, day: date) -> None:
        if not self.first_year <= day.year <= self.last_year:
            raise CalendarNotCovered(
                f"{day} is outside the holiday file, which covers {self.first_year} to {self.last_year}. "
                "Add that year's NYSE holidays to dbt/seeds/market_holidays.csv."
            )


def _dates(start: date, end: date):
    day = start
    while day <= end:
        yield day
        day += timedelta(days=1)
