"""The holiday file in the repo, and the rules its loader enforces."""

from collections import Counter
from pathlib import Path

import pytest

from wealth_pipeline.config import Settings
from wealth_pipeline.trading_calendar import (
    CLOSED,
    COLUMNS,
    EARLY_CLOSE,
    HolidayFileError,
    TradingCalendar,
    read_holidays,
)

HEADER = ",".join(COLUMNS)
SOURCE = '"NYSE Group release, 2025-12-23"'


@pytest.fixture(scope="module")
def holidays():
    return read_holidays(Settings(_env_file=None).holidays_file)


def test_the_file_loads_into_a_calendar(holidays):
    # Loading checks every row: weekdays only, known statuses, close times only on early
    # closes. Building the calendar checks for repeated dates and skipped years.
    calendar = TradingCalendar(holidays)
    assert (calendar.first_year, calendar.last_year) == (2026, 2028)


def test_every_year_has_at_least_nine_closures(holidays):
    # Ten a year, or nine when New Year's Day falls on a Saturday, as in 2028.
    closures = Counter(h.market_date.year for h in holidays if h.status == CLOSED)
    assert closures == {2026: 10, 2027: 10, 2028: 9}


def test_every_early_close_has_a_time_before_the_regular_close(holidays):
    early = [h for h in holidays if h.status == EARLY_CLOSE]
    assert len(early) == 5
    assert all(h.close_time_et is not None and h.close_time_et.hour == 13 for h in early)


def test_rows_are_in_date_order(holidays):
    dates = [h.market_date for h in holidays]
    assert dates == sorted(dates)


def write(tmp_path: Path, *rows: str) -> Path:
    path = tmp_path / "holidays.csv"
    path.write_text("\n".join([HEADER, *rows]) + "\n", encoding="utf-8")
    return path


@pytest.mark.parametrize(
    ("row", "message"),
    [
        (f"2026-11-28,CLOSED,,A Saturday,{SOURCE}", "weekend"),
        (f"2026-11-26,CLOSED,13:00,Thanksgiving Day,{SOURCE}", "no close time"),
        (f"2026-11-27,EARLY_CLOSE,,Day after Thanksgiving,{SOURCE}", "needs a close time"),
        (f"2026-11-27,EARLY_CLOSE,16:00,Day after Thanksgiving,{SOURCE}", "before 16:00"),
        (f"2026-11-27,EARLY_CLOSE,16:30,Day after Thanksgiving,{SOURCE}", "before 16:00"),
        (f"2026-11-27,EARLY_CLOSE,13:00+00:00,Day after Thanksgiving,{SOURCE}", "timezone"),
        (f"2026-11-26,HALF_DAY,,Thanksgiving Day,{SOURCE}", "status must be"),
        (f"26/11/2026,CLOSED,,Thanksgiving Day,{SOURCE}", "isn't a date"),
        ("2026-11-26,CLOSED,,Thanksgiving Day", "expected 5 columns"),
        (f"2026-11-26,CLOSED,,Thanksgiving Day,{SOURCE},extra", "expected 5 columns"),
    ],
)
def test_a_bad_row_is_rejected(tmp_path, row, message):
    with pytest.raises(HolidayFileError, match=message):
        read_holidays(write(tmp_path, row))


def test_an_empty_holiday_file_is_rejected(tmp_path):
    with pytest.raises(HolidayFileError, match="no rows"):
        TradingCalendar.from_file(write(tmp_path))


def test_a_repeated_date_is_rejected(tmp_path):
    path = write(tmp_path, f"2026-11-26,CLOSED,,Thanksgiving Day,{SOURCE}", f"2026-11-26,CLOSED,,Again,{SOURCE}")
    with pytest.raises(HolidayFileError, match="more than once"):
        TradingCalendar.from_file(path)


def test_a_skipped_year_is_rejected(tmp_path):
    path = write(tmp_path, f"2026-11-26,CLOSED,,Thanksgiving Day,{SOURCE}", f"2028-11-23,CLOSED,,Thanksgiving Day,{SOURCE}")
    with pytest.raises(HolidayFileError, match="skips a year"):
        TradingCalendar.from_file(path)


def test_unexpected_columns_are_rejected(tmp_path):
    path = tmp_path / "holidays.csv"
    path.write_text("date,status\n2026-11-26,CLOSED\n", encoding="utf-8")
    with pytest.raises(HolidayFileError, match="expected the columns"):
        read_holidays(path)
