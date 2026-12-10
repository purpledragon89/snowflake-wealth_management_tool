"""Trading days, closing times and the history window, from the real holiday file."""

from datetime import UTC, date, datetime

import pytest

from wealth_pipeline.config import Settings
from wealth_pipeline.trading_calendar import CalendarNotCovered, TradingCalendar


@pytest.fixture(scope="module")
def calendar():
    return TradingCalendar.from_file(Settings(_env_file=None).holidays_file)


@pytest.mark.parametrize(
    ("day", "trading"),
    [
        (date(2026, 12, 7), True),  # an ordinary Monday
        (date(2026, 12, 5), False),  # Saturday
        (date(2026, 12, 6), False),  # Sunday
        (date(2026, 11, 26), False),  # Thanksgiving
        (date(2026, 11, 27), True),  # the early close after it
        (date(2026, 7, 3), False),  # Independence Day, observed on the Friday
        (date(2027, 6, 18), False),  # Juneteenth, observed on the Friday
        (date(2027, 12, 24), False),  # Christmas, observed on the Friday
        (date(2027, 12, 31), True),  # no New Year's holiday is observed for 2028
    ],
)
def test_which_days_are_trading_days(calendar, day, trading):
    assert calendar.is_trading_day(day) is trading


def test_a_regular_close_is_4_pm_new_york_time_in_summer_and_winter(calendar):
    assert calendar.close_time(date(2026, 12, 7)).astimezone(UTC) == datetime(2026, 12, 7, 21, 0, tzinfo=UTC)
    assert calendar.close_time(date(2026, 7, 2)).astimezone(UTC) == datetime(2026, 7, 2, 20, 0, tzinfo=UTC)


def test_an_early_close_is_1_pm_new_york_time(calendar):
    assert calendar.close_time(date(2026, 11, 27)).astimezone(UTC) == datetime(2026, 11, 27, 18, 0, tzinfo=UTC)


def test_a_holiday_or_weekend_has_no_close(calendar):
    with pytest.raises(ValueError, match="isn't a trading day"):
        calendar.close_time(date(2026, 11, 26))
    with pytest.raises(ValueError, match="isn't a trading day"):
        calendar.close_time(date(2026, 12, 5))


def test_close_time_outside_covered_years_raises(calendar):
    with pytest.raises(CalendarNotCovered):
        calendar.close_time(date(2029, 1, 2))


@pytest.mark.parametrize("day", [date(2025, 12, 31), date(2029, 1, 2), date(2029, 1, 6)])
def test_a_date_outside_the_file_raises_instead_of_guessing(calendar, day):
    with pytest.raises(CalendarNotCovered, match="Add that year"):
        calendar.is_trading_day(day)


def test_the_history_window_is_126_trading_days(calendar):
    # 13 weeks behind the first plan's window, so every date keeps its weekday.
    days = calendar.trading_days(date(2026, 3, 9), date(2026, 9, 4))
    assert (len(days), days[0], days[-1]) == (126, date(2026, 3, 9), date(2026, 9, 4))
    assert calendar.next_trading_day(days[-1]) == date(2026, 9, 8)  # after Labor Day


def test_trading_days_edge_cases(calendar):
    assert calendar.trading_days(date(2026, 12, 7), date(2026, 12, 7)) == [date(2026, 12, 7)]
    assert calendar.trading_days(date(2026, 11, 26), date(2026, 11, 26)) == []
    with pytest.raises(ValueError, match="before the start"):
        calendar.trading_days(date(2026, 12, 7), date(2026, 12, 4))
    with pytest.raises(CalendarNotCovered):
        calendar.trading_days(date(2025, 12, 31), date(2026, 1, 5))


def test_the_configured_window_ends_on_the_spec_last_day(calendar):
    settings = Settings(_env_file=None)
    days = calendar.window(settings.history_start, settings.history_trading_days)
    assert (len(days), days[-1]) == (126, date(2026, 9, 4))


def test_window_edge_cases(calendar):
    assert calendar.window(date(2026, 12, 7), 1) == [date(2026, 12, 7)]
    with pytest.raises(ValueError, match="at least one trading day"):
        calendar.window(date(2026, 12, 7), 0)
    with pytest.raises(ValueError, match="isn't a trading day"):
        calendar.window(date(2026, 12, 5), 3)
    with pytest.raises(CalendarNotCovered):
        calendar.window(date(2028, 12, 29), 3)


@pytest.mark.parametrize(
    ("day", "count", "expected"),
    [
        (date(2026, 11, 25), 1, date(2026, 11, 27)),  # skips Thanksgiving
        (date(2026, 12, 24), 1, date(2026, 12, 28)),  # skips Christmas and the weekend
        (date(2026, 7, 6), -1, date(2026, 7, 2)),  # back over the weekend and July 3
        (date(2026, 12, 7), 0, date(2026, 12, 7)),
        (date(2026, 11, 20), 10, date(2026, 12, 7)),  # a dividend's pay date (Decision 3)
    ],
)
def test_add_trading_days(calendar, day, count, expected):
    assert calendar.add_trading_days(day, count) == expected


def test_add_trading_days_needs_a_trading_day_to_start_from(calendar):
    with pytest.raises(ValueError, match="isn't a trading day"):
        calendar.add_trading_days(date(2026, 12, 5), 1)


def test_next_and_previous_trading_days(calendar):
    assert calendar.next_trading_day(date(2026, 12, 5)) == date(2026, 12, 7)
    assert calendar.next_trading_day(date(2026, 12, 7)) == date(2026, 12, 8)
    assert calendar.previous_trading_day(date(2026, 12, 7)) == date(2026, 12, 4)
    assert calendar.previous_trading_day(date(2026, 11, 27)) == date(2026, 11, 25)


def test_stepping_outside_covered_years_raises(calendar):
    with pytest.raises(CalendarNotCovered):
        calendar.add_trading_days(date(2028, 12, 29), 1)
    with pytest.raises(CalendarNotCovered):
        calendar.next_trading_day(date(2028, 12, 29))
    with pytest.raises(CalendarNotCovered):
        calendar.previous_trading_day(date(2026, 1, 2))


def test_a_range_that_leaves_the_file_raises(calendar):
    with pytest.raises(CalendarNotCovered):
        calendar.trading_days(date(2028, 12, 1), date(2029, 1, 31))
