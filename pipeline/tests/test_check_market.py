"""The pre-upload check, on files the fetcher writes from a stub table with made-up prices."""

from datetime import UTC, date, datetime

from test_market import StubDownload, window_days, yahoo_table

from wealth_pipeline import check_market, market

TICKERS = ["AGG", "BRK-B", "EFA", "JNJ", "QQQ", "SPY"]
FIRST, LAST = date(2026, 3, 9), date(2026, 3, 20)
NEXT_MORNING = datetime(2026, 3, 23, 13, 0, tzinfo=UTC)  # 07:00 Mountain, after daylight saving starts


def fetch(calendar, out_dir, **table_options):
    days = window_days(calendar, FIRST, LAST)
    stub = StubDownload(yahoo_table(days, TICKERS, **table_options))
    market.MarketFetcher(calendar, TICKERS, out_dir, download=stub, now=lambda: NEXT_MORNING).fetch(FIRST, LAST)
    return calendar.trading_days(FIRST, LAST)


def test_good_files_pass(calendar, tmp_path):
    days = fetch(calendar, tmp_path, dividends=[("JNJ", date(2026, 3, 12), 1.34)])
    report = check_market.check(tmp_path, days, TICKERS)
    assert report.failed == 0, report.lines
    assert any("JNJ's ex-dividend dates" in line and "2026-03-12 1.34" in line for line in report.lines)


def test_a_split_fails(calendar, tmp_path):
    days = fetch(calendar, tmp_path, splits=[("SPY", date(2026, 3, 16), 2.0)])
    report = check_market.check(tmp_path, days, TICKERS)
    assert any(line.startswith("FAIL: no universe ticker split") and "SPY on 2026-03-16" in line for line in report.lines)


def test_one_close_off_a_whole_cent_is_noted_not_failed(calendar, tmp_path):
    days = fetch(
        calendar,
        tmp_path,
        dividends=[("JNJ", date(2026, 3, 12), 1.34)],
        closes=[("JNJ", date(2026, 3, 13), 137.4149932861328)],
    )
    report = check_market.check(tmp_path, days, TICKERS)
    assert report.failed == 0, report.lines
    assert "CHECK BY HAND: JNJ's close on 2026-03-13 is off a whole cent, once; staging rounds it to the cent" in report.lines


def test_closes_off_a_whole_cent_on_two_days_fail(calendar, tmp_path):
    # Yahoo divides a ticker's whole history by a later split's ratio, such as 588.73 / 8.
    closes = [("SPY", date(2026, 3, 10), 73.59124755859375), ("SPY", date(2026, 3, 11), 77.36125183105469)]
    days = fetch(calendar, tmp_path, closes=closes)
    report = check_market.check(tmp_path, days, TICKERS)
    assert any(
        line.startswith("FAIL: no ticker has closes off a whole cent") and "SPY on 2 days from 2026-03-10 to 2026-03-11" in line
        for line in report.lines
    )


def test_a_missing_date_fails(calendar, tmp_path):
    days = fetch(calendar, tmp_path)
    report = check_market.check(tmp_path, [*days, date(2026, 3, 23)], TICKERS)
    assert report.lines[0].startswith("FAIL: each of the")


def test_a_ticker_not_in_the_files_fails(calendar, tmp_path):
    days = fetch(calendar, tmp_path)
    report = check_market.check(tmp_path, days, [*TICKERS, "ZZZ"])
    assert any(line.startswith("FAIL: every prices file has a close for every universe ticker") for line in report.lines)
