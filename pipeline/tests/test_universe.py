"""The universe file: the checks on any version of it, and what the 2026-09-09 version holds."""

from collections import Counter
from datetime import date

import pytest

from wealth_pipeline.config import Settings
from wealth_pipeline.universe import COLUMNS, UniverseFileError, read_universe


@pytest.fixture(scope="module")
def universe():
    return read_universe(Settings(_env_file=None).universe_file)


# The seed as built on 2026-12-09 (build plan, step 3)


def test_the_universe_is_99_companies_and_4_etfs(universe):
    assert Counter(security.security_type for security in universe) == {"EQUITY": 99, "ETF": 4}


def test_the_etfs_cover_each_asset_class(universe):
    etfs = {security.ticker: security.asset_class for security in universe if security.security_type == "ETF"}
    assert etfs == {"SPY": "US_EQUITY", "QQQ": "US_EQUITY", "EFA": "INTL_EQUITY", "AGG": "BOND"}


def test_every_row_is_as_of_the_demos_first_day(universe):
    assert {security.as_of for security in universe} == {date(2026, 9, 9)}


def test_share_classes_are_held_once_and_written_with_a_hyphen(universe):
    by_ticker = {security.ticker: security for security in universe}
    assert "BRK-B" in by_ticker and "GOOGL" in by_ticker
    assert "GOOG" not in by_ticker
    assert by_ticker["BRK-B"].share_class_note and by_ticker["GOOGL"].share_class_note


def test_the_index_changes_up_to_2026_09_09_are_applied_and_later_ones_arent(universe):
    tickers = {security.ticker for security in universe}
    assert {"UBER", "MU", "LRCX", "AMAT", "GEV", "BNY"} <= tickers  # added or renamed by 2026-09-09
    assert not {"CHTR", "PYPL", "AIG", "MET", "TGT", "BK", "HON"} & tickers  # removed or renamed by then
    assert {"NKE", "SPG", "CL"} <= tickers  # removed on 2026-09-21, after the demo's first day
    assert not {"DELL", "PANW", "ANET", "SNDK"} & tickers  # added on 2026-09-21
    assert "HONA" not in tickers  # a member, but its first close is 2026-06-15, inside the history


# The checks


def write(tmp_path, *rows):
    path = tmp_path / "universe.csv"
    path.write_text("\n".join([",".join(COLUMNS), *rows]) + "\n", encoding="utf-8")
    return path


GOOD = "AAPL,0000320193,Apple Inc.,EQUITY,US_EQUITY,,S&P 100,2026-09-09"
GOOD_ETF = "SPY,,SPDR S&P 500 ETF Trust,ETF,US_EQUITY,,Benchmark,2026-09-09"


def test_a_good_file_reads(tmp_path):
    securities = read_universe(write(tmp_path, GOOD, GOOD_ETF))
    assert [(s.ticker, s.cik) for s in securities] == [("AAPL", "0000320193"), ("SPY", None)]


@pytest.mark.parametrize(
    ("row", "message"),
    [
        ("BRK.B,0001067983,Berkshire,EQUITY,US_EQUITY,,S&P 100,2026-09-09", "isn't a ticker"),
        ("aapl,0000320193,Apple Inc.,EQUITY,US_EQUITY,,S&P 100,2026-09-09", "isn't a ticker"),
        ("AAPL,320193,Apple Inc.,EQUITY,US_EQUITY,,S&P 100,2026-09-09", "ten digits"),
        ("AAPL,,Apple Inc.,EQUITY,US_EQUITY,,S&P 100,2026-09-09", "ten digits"),
        ("SPY,0000884394,SPDR,ETF,US_EQUITY,,Benchmark,2026-09-09", "no CIK"),
        ("AAPL,0000320193,Apple Inc.,STOCK,US_EQUITY,,S&P 100,2026-09-09", "security type"),
        ("AAPL,0000320193,Apple Inc.,EQUITY,EQUITY,,S&P 100,2026-09-09", "asset class"),
        ("AAPL,0000320193,Apple Inc.,EQUITY,US_EQUITY,,S&P 100,09/09/2026", "isn't a date"),
        ("AAPL,0000320193,Apple Inc.,EQUITY,US_EQUITY,,S&P 100", "columns"),
    ],
)
def test_a_bad_row_is_rejected(tmp_path, row, message):
    with pytest.raises(UniverseFileError, match=message):
        read_universe(write(tmp_path, row))


def test_a_repeated_ticker_or_cik_is_rejected(tmp_path):
    with pytest.raises(UniverseFileError, match="ticker appears more than once"):
        read_universe(write(tmp_path, GOOD, GOOD))
    twin = "GOOG,0000320193,Apple Inc.,EQUITY,US_EQUITY,,S&P 100,2026-09-09"
    with pytest.raises(UniverseFileError, match="CIK appears more than once"):
        read_universe(write(tmp_path, GOOD, twin))
