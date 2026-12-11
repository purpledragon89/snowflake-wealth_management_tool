"""Fetches a range of market data dates and loads them into bronze (build plan, step 5).

The command line (wealth fetch-market, wealth load-market) and the Prefect flows (step 11) both
call these. Fetching needs no Snowflake role; checking the stage and loading use the ingest
service, and the audit's lookups use the transform service.
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Sequence
from datetime import date, datetime
from typing import TYPE_CHECKING

from wealth_pipeline import delivery, market, snowflake_io, universe
from wealth_pipeline.config import Settings
from wealth_pipeline.trading_calendar import TradingCalendar

if TYPE_CHECKING:
    from snowflake.connector import SnowflakeConnection

log = logging.getLogger(__name__)


def calendar(settings: Settings) -> TradingCalendar:
    return TradingCalendar.from_file(settings.holidays_file)


def history_days(settings: Settings, cal: TradingCalendar | None = None) -> list[date]:
    """The history window's trading days: HISTORY_TRADING_DAYS of them from HISTORY_START."""
    cal = cal or calendar(settings)
    return cal.window(settings.history_start, settings.history_trading_days)


def fetcher(
    settings: Settings,
    *,
    ingest: SnowflakeConnection | None = None,
    now: Callable[[], datetime] | None = None,
    download: market.Download | None = None,
) -> market.MarketFetcher:
    """A fetcher for the universe. With an ingest connection, it also skips dates already on the stage."""
    lookup = None
    if ingest is not None:
        lookup = lambda paths: snowflake_io.stage_paths_present(ingest, paths)  # noqa: E731
    return market.MarketFetcher(
        calendar(settings),
        universe.tickers(settings.universe_file),
        settings.out_dir,
        download=download,
        stage_lookup=lookup,
        now=now,
    )


def manifests(settings: Settings, days: Sequence[date]) -> list[delivery.Manifest]:
    """The local Yahoo manifests for the days. A day without one hasn't been fetched."""
    found, missing = [], []
    for day in days:
        manifest = delivery.read_manifest(settings.out_dir, market.SOURCE, day)
        (found if manifest is not None else missing).append(manifest or day)
    if missing:
        raise FileNotFoundError(
            f"{len(missing)} dates have no Yahoo manifest in {settings.out_dir}, such as {missing[0]}. Fetch them first."
        )
    return found


def load(
    settings: Settings,
    ingest: SnowflakeConnection,
    transform: SnowflakeConnection,
    days: Sequence[date],
    flow_run_id: str | None = None,
) -> dict[str, str]:
    """PUTs, COPYs and audits the Yahoo files for the days. Raises LoadIncomplete unless all load."""
    return snowflake_io.copy_and_audit(ingest, transform, settings.out_dir, manifests(settings, days), flow_run_id)
