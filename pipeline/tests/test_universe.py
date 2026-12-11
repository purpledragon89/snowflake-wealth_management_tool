"""The universe file: the checks on any version of it, and what the 2026-09-09 version holds."""

from collections import Counter
from datetime import date

import pytest

from wealth_pipeline.config import Settings
from wealth_pipeline.universe import COLUMNS, SECTORS, UniverseFileError, read_universe


@pytest.fixture(scope="module")
def universe():
    return read_universe(Settings(_env_file=None).universe_file)


# The seed as built on 2026-12-09 (build plan, step 3)


def test_the_universe_is_97_companies_and_4_etfs(universe):
    assert Counter(security.security_type for security in universe) == {"EQUITY": 97, "ETF": 4}


def test_the_etfs_cover_each_asset_class(universe):
    etfs = {security.ticker: security.asset_class for security in universe if security.security_type == "ETF"}
    assert etfs == {"SPY": "US_EQUITY", "QQQ": "US_EQUITY", "EFA": "INTL_EQUITY", "AGG": "BOND"}


def test_every_company_has_a_gics_sector_and_no_etf_does(universe):
    sectors = Counter(security.sector for security in universe if security.security_type == "EQUITY")
    assert set(sectors) <= SECTORS and sum(sectors.values()) == 97
    assert all(security.sector is None for security in universe if security.security_type == "ETF")


def test_the_sector_counts_are_the_ones_reviewed(universe):
    # Prepared 2026-12-10 from Wikipedia's S&P 500 article, revision 1373104626, matched by CIK.
    sectors = Counter(security.sector for security in universe if security.sector)
    assert sectors == {
        "Information Technology": 26, "Health Care": 17, "Industrials": 12, "Consumer Staples": 9,
        "Financials": 9, "Communication Services": 8, "Consumer Discretionary": 8, "Real Estate": 3,
        "Utilities": 3, "Energy": 1, "Materials": 1,
    }


def test_every_row_is_as_of_the_demos_first_day(universe):
    assert {security.as_of for security in universe} == {date(2026, 9, 9)}


def test_share_classes_are_held_once_and_written_with_a_hyphen(universe):
    by_ticker = {security.ticker: security for security in universe}
    assert "BRK-B" in by_ticker and "GOOGL" in by_ticker
    assert "GOOG" not in by_ticker
    assert by_ticker["BRK-B"].share_class_note and by_ticker["GOOGL"].share_class_note


def test_the_index_changes_up_to_2026_09_09_are_applied_and_later_ones_arent(universe):
    tickers = {security.ticker for security in universe}
    assert {"UBER", "MU", "LRCX", "AMAT", "GEV"} <= tickers  # added by 2026-09-09
    assert not {"CHTR", "PYPL", "AIG", "MET", "TGT", "BK", "HON"} & tickers  # removed or renamed by then
    assert {"NKE", "SPG", "CL"} <= tickers  # removed on 2026-09-21, after the demo's first day
    assert "HONA" not in tickers  # a member, but its first close is 2026-06-15, inside the history


# The 14 S&P 100 members whose filing text lacks Item 1A or Item 7 as its own item, and the 14
# largest S&P 500 companies on 2026-09-09 whose filings have both and whose prices pass
# check-market (build plan, step 16). S&P Global and Sandisk were picked first: Yahoo records
# S&P Global's spin-off as a split, and Sandisk's split after the window divides its history.
REPLACED = {"JPM", "USB", "WFC", "BNY", "IBM", "CVX", "DE", "GE", "INTC", "MCD", "C", "MS", "COP", "XOM"}
REPLACEMENTS = {"DELL", "PANW", "ANET", "STX", "ADI", "WDC", "GLW", "TJX", "VRTX", "PLD", "PH", "FTNT", "MPC", "SYK"}
# Left out because Yahoo's prices for them are split-adjusted inside the window (Decision 8):
# Booking and FedEx, S&P 100 members dropped with no replacement, and the first two picks.
DROPPED_FOR_A_SPLIT = {"BKNG", "FDX", "SPGI", "SNDK"}


def test_fourteen_members_are_replaced_by_the_next_largest_with_filing_text(universe):
    by_ticker = {security.ticker: security for security in universe}
    assert not REPLACED & set(by_ticker)
    assert REPLACEMENTS <= set(by_ticker)
    from_sp500 = {s.ticker for s in universe if s.source.startswith("S&P 500 on 2026-09-09")}
    assert from_sp500 == REPLACEMENTS


def test_companies_with_split_adjusted_prices_are_left_out(universe):
    assert not DROPPED_FOR_A_SPLIT & {security.ticker for security in universe}


# The checks


def write(tmp_path, *rows):
    path = tmp_path / "universe.csv"
    path.write_text("\n".join([",".join(COLUMNS), *rows]) + "\n", encoding="utf-8")
    return path


GOOD = "AAPL,0000320193,Apple Inc.,EQUITY,US_EQUITY,Information Technology,,S&P 100,2026-09-09"
GOOD_ETF = "SPY,,SPDR S&P 500 ETF Trust,ETF,US_EQUITY,,,Benchmark,2026-09-09"


def test_a_good_file_reads(tmp_path):
    securities = read_universe(write(tmp_path, GOOD, GOOD_ETF))
    assert [(s.ticker, s.cik) for s in securities] == [("AAPL", "0000320193"), ("SPY", None)]


@pytest.mark.parametrize(
    ("row", "message"),
    [
        ("BRK.B,0001067983,Berkshire,EQUITY,US_EQUITY,Financials,,S&P 100,2026-09-09", "isn't a ticker"),
        ("aapl,0000320193,Apple Inc.,EQUITY,US_EQUITY,Information Technology,,S&P 100,2026-09-09", "isn't a ticker"),
        ("AAPL,320193,Apple Inc.,EQUITY,US_EQUITY,Information Technology,,S&P 100,2026-09-09", "ten digits"),
        ("AAPL,,Apple Inc.,EQUITY,US_EQUITY,Information Technology,,S&P 100,2026-09-09", "ten digits"),
        ("SPY,0000884394,SPDR,ETF,US_EQUITY,,,Benchmark,2026-09-09", "no CIK"),
        ("AAPL,0000320193,Apple Inc.,STOCK,US_EQUITY,Information Technology,,S&P 100,2026-09-09", "security type"),
        ("AAPL,0000320193,Apple Inc.,EQUITY,EQUITY,Information Technology,,S&P 100,2026-09-09", "asset class"),
        ("AAPL,0000320193,Apple Inc.,EQUITY,US_EQUITY,Information Technology,,S&P 100,09/09/2026", "isn't a date"),
        ("AAPL,0000320193,Apple Inc.,EQUITY,US_EQUITY,,,S&P 100,2026-09-09", "GICS sectors"),
        ("AAPL,0000320193,Apple Inc.,EQUITY,US_EQUITY,Technology,,S&P 100,2026-09-09", "GICS sectors"),
        ("SPY,,SPDR,ETF,US_EQUITY,Financials,,Benchmark,2026-09-09", "has none"),
        ("AAPL,0000320193,Apple Inc.,EQUITY,US_EQUITY,Information Technology,,S&P 100", "columns"),
    ],
)
def test_a_bad_row_is_rejected(tmp_path, row, message):
    with pytest.raises(UniverseFileError, match=message):
        read_universe(write(tmp_path, row))


def test_a_repeated_ticker_or_cik_is_rejected(tmp_path):
    with pytest.raises(UniverseFileError, match="ticker appears more than once"):
        read_universe(write(tmp_path, GOOD, GOOD))
    twin = "GOOG,0000320193,Apple Inc.,EQUITY,US_EQUITY,Information Technology,,S&P 100,2026-09-09"
    with pytest.raises(UniverseFileError, match="CIK appears more than once"):
        read_universe(write(tmp_path, GOOD, twin))
