"""The batch flows: daily_batch, catch_up and first_run (design plan, Part C, Flows).

Every task follows the same rules:

- **No results kept.** persist_result=False and cache_policy=NO_CACHE. Tasks return dates, paths
  and counts, never rows, so no generated record reaches Prefect's storage.
- **No record contents in logs.** batch.py logs dates, paths, statuses and counts only.
- **One batch run at a time.** daily_batch, catch_up and first_run hold the global concurrency
  limit wealth-batch, of one slot, while they write, and so do the command line's writes
  (batch_lock.py). A second run waits for the first.
- **Nothing is scheduled.** catch_up runs by hand before the project is used or demoed:
  `uv run wealth catch-up`, or from the Prefect UI.
- **Oldest date first, stopping at the first failure,** because each date's positions follow
  from the day before.
"""

from __future__ import annotations

import logging
from datetime import date

from prefect import flow, task
from prefect.cache_policies import NO_CACHE

from wealth_pipeline import batch as batch_module
from wealth_pipeline import dbt_runner, market
from wealth_pipeline.batch import Batch
from wealth_pipeline.batch_lock import batch_lock
from wealth_pipeline.config import Settings
from wealth_pipeline.delivery import Manifest
from wealth_pipeline.world import load_world
from wealth_pipeline.writers import mappings

log = logging.getLogger(__name__)

NO_RESULTS = {"persist_result": False, "cache_policy": NO_CACHE}
MARKET_RETRIES, MARKET_RETRY_DELAY = 8, 30 * 60


def _flow_run_id() -> str | None:
    from prefect.runtime import flow_run

    return str(flow_run.id) if flow_run.id else None


# -- tasks ---------------------------------------------------------------------------------------


@task(**NO_RESULTS, retries=MARKET_RETRIES, retry_delay_seconds=MARKET_RETRY_DELAY, task_run_name="fetch_market-{day}")
def fetch_market(batch: Batch, day: date) -> str:
    """Raises MarketDataNotReady while a close is missing or Yahoo throttles, which Prefect retries."""
    return batch.fetch_market(day).status.value


@task(**NO_RESULTS, task_run_name="load_market-{days[0]}")
def load_market(batch: Batch, days: list[date]) -> int:
    return batch.load_market(days)


@task(**NO_RESULTS, task_run_name="record_closes-{day}")
def record_closes(batch: Batch, day: date) -> int:
    return batch.record_closes(day)


@task(**NO_RESULTS, task_run_name="replay-{day}")
def replay(batch: Batch, day: date) -> None:
    batch.replay(day)


@task(**NO_RESULTS, task_run_name="write_files-{day}")
def write_files(batch: Batch, day: date) -> list[Manifest]:
    return batch.write_files(day)


@task(**NO_RESULTS, task_run_name="write_notes-{day}")
def write_notes(batch: Batch, day: date) -> list[Manifest]:
    """Notes for the date, if NOTES_MODEL is set and the date has none yet (build plan, step 14)."""
    from wealth_pipeline.writers import notes

    manifest = notes.write_for_date(batch, day)
    return [manifest] if manifest else []


@task(**NO_RESULTS, task_run_name="write_calls-{day}")
def write_calls(batch: Batch, day: date) -> list[Manifest]:
    """Call transcripts for the date, if NOTES_MODEL is set and the date has none yet (spec, 14)."""
    from wealth_pipeline.writers import calls

    manifest = calls.write_for_date(batch, day)
    return [manifest] if manifest else []


@task(**NO_RESULTS, task_run_name="load_files-{day}")
def load_files(batch: Batch, day: date, manifests: list[Manifest]) -> int:
    return len(batch.load_files(manifests))


@task(**NO_RESULTS)
def dbt_seed(settings: Settings) -> None:
    dbt_runner.seed(settings)


@task(**NO_RESULTS)
def build_demo_today(settings: Settings) -> None:
    dbt_runner.build_demo_today(settings)


@task(**NO_RESULTS)
def build_warehouse(settings: Settings, through: date) -> None:
    dbt_runner.build_warehouse(settings, through)


@task(**NO_RESULTS)
def write_mappings(settings: Settings) -> dict[str, int]:
    return mappings.write(load_world(settings), settings.out_dir)


# -- one date ------------------------------------------------------------------------------------


def run_date(batch: Batch, day: date) -> bool:
    """Runs one business date end to end. False if the day hasn't closed yet, which isn't an error."""
    if fetch_market(batch, day) == market.FetchStatus.NOT_CLOSED_YET.value:
        log.info("%s hasn't closed yet; nothing to do until it has", day)
        return False
    load_market(batch, [day])
    record_closes(batch, day)
    replay(batch, day)
    manifests = write_files(batch, day)
    manifests += write_notes(batch, day)
    manifests += write_calls(batch, day)
    load_files(batch, day, manifests)
    return True


# -- flows ---------------------------------------------------------------------------------------


@flow(name="daily_batch")
def daily_batch(business_date: date | None = None) -> str:
    """One business date, the demo's today by default, then the build. Runnable by hand for any date."""
    settings = Settings()
    batch = batch_module.open_batch(settings, _flow_run_id())
    try:
        with batch_lock():
            day = business_date or batch.demo_today()
            if not run_date(batch, day):
                return f"{day}: not closed yet"
            build_warehouse(settings, day)
            return f"{day}: done"
    finally:
        batch_module.close_batch(batch)


@flow(name="catch_up")
def catch_up(through: date | None = None, build: bool = True) -> list[str]:
    """Brings the project up to date, run by hand before using or demoing it (build plan, step 12).

    Loads every date after the last complete one, through the demo's today by default, oldest
    first, then builds silver, its AI enrichment, gold and AML with their tests. The build runs
    even when no date was pending, so a change to the models takes effect, and it's cheap: each
    model takes only what's new. first_run passes build=False, because on a new account the build
    waits for step 3.
    """
    settings = Settings()
    batch = batch_module.open_batch(settings, _flow_run_id())
    try:
        with batch_lock():
            through = through or batch.demo_today()
            done = []
            for day in batch.pending_dates(through):
                if not run_date(batch, day):
                    break
                done.append(day.isoformat())
            log.info("catch_up: %d dates through %s", len(done), through)
            if build:
                build_warehouse(settings, through)
            return done
    finally:
        batch_module.close_batch(batch)


@flow(name="first_run")
def first_run(through: date | None = None) -> list[str]:
    """Once: seeds, mappings, policy statements, the market backfill, then catch_up through the history."""
    from wealth_pipeline.flows.documents import ips_documents

    settings = Settings()
    dbt_seed(settings)
    counts = write_mappings(settings)
    log.info(
        "Wrote %d mapping rows to %s/mappings. Load them as SECURITYADMIN: snowflake/run_step2.sh --mappings",
        sum(counts.values()),
        settings.out_dir,
    )
    ips_documents()

    batch = batch_module.open_batch(settings, _flow_run_id())
    try:
        with batch_lock():
            last = through or batch.history_days[-1]
            days = batch.calendar.trading_days(batch.first_day, last)
            # One download covers the window; delivered days cost nothing on a rerun.
            fetch_market(batch, last)
            load_market(batch, days)
            record_closes(batch, last)
    finally:
        batch_module.close_batch(batch)
    build_demo_today(settings)
    return catch_up(through=last, build=False)
