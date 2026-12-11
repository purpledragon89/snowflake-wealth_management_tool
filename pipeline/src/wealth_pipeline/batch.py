"""One business date's work, end to end, for the flows and the command line (design plan, Part C).

For each date, in order:

1. fetch_market      local      the date's prices and actions from Yahoo, unless already delivered
2. load_market       ingest     PUT, COPY and audit the two market files, unless already LOADED
3. record_closes     transform  dbt builds PRICES_DAILY through the date, unless it's recorded
4. replay            transform  reads the date's closes and actions; the ledger steps to it
5. write_files       local      custodian, CRM and compliance files, with their manifests
6. write_notes       transform  AI_COMPLETE, when NOTES_MODEL is set (build plan, step 14)
7. write_calls       transform  AI_COMPLETE, call transcripts, when NOTES_MODEL is set
8. load_files        ingest     PUT, COPY and audit the date's files; fails unless all LOADED

A Batch holds one run's connections and the replay, so catch_up can write a run of dates in
one pass: the replay starts at the first history date and keeps its state between dates.
Nothing here logs record contents, only dates, paths, statuses and counts.
"""

from __future__ import annotations

import logging
from collections.abc import Callable, Sequence
from datetime import date
from typing import TYPE_CHECKING

from wealth_pipeline import dbt_runner, delivery, generate, market, market_load, snowflake_io, universe
from wealth_pipeline.config import Settings
from wealth_pipeline.fees import FeeSchedule
from wealth_pipeline.sim import ledger as ledger_module
from wealth_pipeline.trading_calendar import TradingCalendar
from wealth_pipeline.world import load_world

if TYPE_CHECKING:
    from snowflake.connector import SnowflakeConnection

log = logging.getLogger(__name__)


def market_paths(day: date) -> list[str]:
    return [delivery.stage_path(market.SOURCE, entity, day, 1, "csv.gz") for entity in ("prices", "actions")]


class Batch:
    def __init__(
        self,
        settings: Settings,
        ingest: SnowflakeConnection,
        transform: SnowflakeConnection,
        *,
        flow_run_id: str | None = None,
        calendar: TradingCalendar | None = None,
        read_market: Callable[[SnowflakeConnection, date, date], ledger_module.Market] = ledger_module.read_market,
    ) -> None:
        self.settings = settings
        self.ingest = ingest
        self.transform = transform
        self.flow_run_id = flow_run_id
        self.calendar = calendar or market_load.calendar(settings)
        self.history_days = market_load.history_days(settings, self.calendar)
        self.first_day = self.history_days[0]
        self._read_market = read_market
        self._generator: generate.Generator | None = None
        self._market: ledger_module.Market | None = None

    # -- which dates to run ----------------------------------------------------------------------

    def demo_today(self) -> date:
        return snowflake_io.demo_today(self.transform)

    def expected_paths(self, day: date) -> list[str]:
        return sorted([*market_paths(day), *generate.expected_paths(day, self.calendar)])

    def pending_dates(self, through: date) -> list[date]:
        """The trading days through `through` after the last one whose files all loaded, oldest first.

        A date is complete when every file it delivers has a LOADED audit row. Notes and call
        transcripts aren't counted: they're written on their own schedule (step 14).
        """
        days = self.calendar.trading_days(self.first_day, through)
        paths = {day: self.expected_paths(day) for day in days}
        audited = snowflake_io.audit_statuses(self.transform, [p for day_paths in paths.values() for p in day_paths])
        complete = [all(snowflake_io.LOADED in audited.get(p, set()) for p in paths[day]) for day in days]
        last_complete = max((i for i, done in enumerate(complete) if done), default=-1)
        # Every date after the last complete one runs, and so does any gap before it.
        return [day for i, day in enumerate(days) if i > last_complete or not complete[i]]

    # -- market data -----------------------------------------------------------------------------

    def fetch_market(self, day: date) -> market.FetchResult:
        """Fetches every undelivered date from the first history date through day. Raises MarketDataNotReady to retry."""
        fetcher = market_load.fetcher(self.settings, ingest=self.ingest)
        result = fetcher.fetch(self.first_day, day)
        log.info("fetch_market %s: %s, %d dates fetched", day, result.status.value, len(result.fetched))
        return result

    def load_market(self, days: Sequence[date]) -> int:
        """Loads the market files of each date not LOADED yet. Returns how many dates it loaded."""
        paths = [p for day in days for p in market_paths(day)]
        audited = snowflake_io.audit_statuses(self.transform, paths)
        todo = [day for day in days if not all(snowflake_io.LOADED in audited.get(p, set()) for p in market_paths(day))]
        if todo:
            market_load.load(self.settings, self.ingest, self.transform, todo, self.flow_run_id)
        log.info("load_market: %d of %d dates loaded now, the rest were already", len(todo), len(days))
        return len(todo)

    def recorded_closes(self, day: date) -> int:
        """How many closes PRICES_DAILY holds for day; 0 before dbt has built it, on the first run."""
        built = snowflake_io.query(
            self.transform,
            "SELECT COUNT(*) AS tables FROM WEALTH.INFORMATION_SCHEMA.TABLES WHERE table_schema = %s AND table_name = %s",
            ("SILVER", "PRICES_DAILY"),
        )
        if not built or not built[0]["tables"]:
            return 0
        rows = snowflake_io.query(
            self.transform, "SELECT COUNT(*) AS closes FROM WEALTH.SILVER.PRICES_DAILY WHERE business_date = %s", (day,)
        )
        return rows[0]["closes"] if rows else 0

    def record_closes(self, day: date) -> int:
        """Runs dbt for PRICES_DAILY through day, unless every close for day is already recorded."""
        expected = len(universe.tickers(self.settings.universe_file))
        if self.recorded_closes(day) == expected:
            log.info("record_closes %s: already recorded", day)
            return expected
        return dbt_runner.record_closes(self.settings, self.transform, day)

    # -- the synthetic sources -------------------------------------------------------------------

    def replay(self, day: date) -> None:
        """Reads the closes and actions the replay needs, then steps the ledger to day."""
        if self._generator is None:
            self._market = self._read_market(self.transform, self.first_day, day)
            world = load_world(self.settings, self.calendar)
            fees = FeeSchedule.from_file(self.settings.fee_schedule_file)
            self._generator = generate.Generator(world, self._market, self.calendar, fees, self.history_days)
        elif self._generator.day is not None and day > self._generator.day:
            start = self.calendar.next_trading_day(self._generator.day)
            self._market.add(self._read_market(self.transform, start, day))
        if self._generator.day is not None and day < self._generator.day:
            raise ValueError(f"the replay is at {self._generator.day}; dates run oldest first, so {day} can't run now")
        self._generator.advance_to(day)
        log.info("replay: at %s", day)

    def write_files(self, day: date) -> list[delivery.Manifest]:
        if self._generator is None or self._generator.day != day:
            raise ValueError(f"replay {day} before writing its files")
        manifests = self._generator.write(self.settings.out_dir)
        log.info("write_files %s: %d files", day, sum(len(m.files) for m in manifests))
        return manifests

    def load_files(self, manifests: Sequence[delivery.Manifest]) -> dict[str, str]:
        statuses = snowflake_io.copy_and_audit(self.ingest, self.transform, self.settings.out_dir, manifests, self.flow_run_id)
        log.info("load_files: %d files LOADED", len(statuses))
        return statuses

    def generator(self) -> generate.Generator:
        if self._generator is None:
            raise ValueError("nothing replayed yet")
        return self._generator


def open_batch(settings: Settings, flow_run_id: str | None = None) -> Batch:
    """A Batch with fresh connections for both service users. Close them with close_batch."""
    ingest = snowflake_io.connect(settings, snowflake_io.Service.INGEST)
    try:
        transform = snowflake_io.connect(settings, snowflake_io.Service.TRANSFORM)
    except Exception:
        ingest.close()
        raise
    return Batch(settings, ingest, transform, flow_run_id=flow_run_id)


def close_batch(batch: Batch) -> None:
    for conn in (batch.ingest, batch.transform):
        try:
            conn.close()
        except Exception:  # noqa: BLE001 - closing is best effort; the run's result stands
            log.warning("a connection didn't close cleanly")
