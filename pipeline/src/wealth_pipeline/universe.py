"""The company universe, from dbt/seeds/universe.csv, which dbt and the pipeline both read.

The S&P 100 as it stood on 2026-09-09, the demo's today when the universe was set, plus four
ETFs. Companies with two listed share classes appear once. A company is left out if it has no
close for part of the history window (design plan, Part G; build plan, step 3). Each company carries
its GICS sector, from Wikipedia's S&P 500 article at revision 1373104626 (step 3's build plan, step 1).
"""

from __future__ import annotations

import csv
import re
from dataclasses import dataclass
from datetime import date
from pathlib import Path

COLUMNS = ["ticker", "cik", "company_name", "security_type", "asset_class", "sector", "share_class_note", "source", "as_of"]
SECURITY_TYPES = {"EQUITY", "ETF"}
ASSET_CLASSES = {"US_EQUITY", "INTL_EQUITY", "BOND"}
# The eleven GICS sectors. A company has one; an ETF holds many, so it has none.
SECTORS = {
    "Communication Services", "Consumer Discretionary", "Consumer Staples", "Energy", "Financials",
    "Health Care", "Industrials", "Information Technology", "Materials", "Real Estate", "Utilities",
}
# Upper-case letters, with a hyphen before a share class, as Yahoo and the universe write BRK-B.
TICKER = re.compile(r"[A-Z]{1,5}(-[A-Z])?")
CIK = re.compile(r"\d{10}")


class UniverseFileError(ValueError):
    """The universe file breaks one of its rules."""


@dataclass(frozen=True)
class Security:
    ticker: str
    cik: str | None
    company_name: str
    security_type: str
    asset_class: str
    sector: str | None
    share_class_note: str | None
    source: str
    as_of: date


def read_universe(path: Path) -> list[Security]:
    """Reads the universe file, checking each row and the file as a whole."""
    with path.open(newline="", encoding="utf-8") as file:
        reader = csv.DictReader(file)
        if reader.fieldnames != COLUMNS:
            raise UniverseFileError(f"{path.name}: expected the columns {COLUMNS}, found {reader.fieldnames}")
        securities = [_parse_row(row, f"{path.name}, line {line}") for line, row in enumerate(reader, start=2)]

    if not securities:
        raise UniverseFileError(f"{path.name} has no rows")
    tickers = [security.ticker for security in securities]
    if len(set(tickers)) != len(tickers):
        raise UniverseFileError(f"{path.name}: a ticker appears more than once")
    ciks = [security.cik for security in securities if security.cik]
    if len(set(ciks)) != len(ciks):
        raise UniverseFileError(f"{path.name}: a CIK appears more than once, so a company is listed twice")
    return securities


def tickers(path: Path) -> list[str]:
    """Every ticker in the universe, in file order."""
    return [security.ticker for security in read_universe(path)]


def _parse_row(row: dict[str, str | None], where: str) -> Security:
    if None in row or any(value is None for value in row.values()):
        raise UniverseFileError(f"{where}: expected {len(COLUMNS)} columns")
    ticker = row["ticker"]
    if not TICKER.fullmatch(ticker):
        raise UniverseFileError(f"{where}: {ticker!r} isn't a ticker like AAPL or BRK-B")
    security_type, asset_class = row["security_type"], row["asset_class"]
    if security_type not in SECURITY_TYPES:
        raise UniverseFileError(f"{where}: the security type must be one of {sorted(SECURITY_TYPES)}")
    if asset_class not in ASSET_CLASSES:
        raise UniverseFileError(f"{where}: the asset class must be one of {sorted(ASSET_CLASSES)}")
    cik = row["cik"] or None
    if security_type == "EQUITY" and (cik is None or not CIK.fullmatch(cik)):
        raise UniverseFileError(f"{where}: a company needs its CIK as ten digits")
    if security_type == "ETF" and cik is not None:
        raise UniverseFileError(f"{where}: an ETF files no 10-K, so it has no CIK")
    sector = row["sector"] or None
    if security_type == "EQUITY" and sector not in SECTORS:
        raise UniverseFileError(f"{where}: a company needs one of the eleven GICS sectors, such as Health Care")
    if security_type == "ETF" and sector is not None:
        raise UniverseFileError(f"{where}: an ETF holds many sectors, so it has none")
    if not row["company_name"] or not row["source"]:
        raise UniverseFileError(f"{where}: the company name and source can't be empty")
    try:
        as_of = date.fromisoformat(row["as_of"])
    except ValueError as error:
        raise UniverseFileError(f"{where}: {row['as_of']!r} isn't a date like 2026-09-09") from error
    return Security(
        ticker=ticker,
        cik=cik,
        company_name=row["company_name"],
        security_type=security_type,
        asset_class=asset_class,
        sector=sector,
        share_class_note=row["share_class_note"] or None,
        source=row["source"],
        as_of=as_of,
    )
