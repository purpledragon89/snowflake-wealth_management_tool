"""Serves the flows to the local Prefect server: `uv run python -m wealth_pipeline.serve` (design plan, Part C).

catch_up runs every weekday at 07:00 Mountain. daily_batch, first_run and ips_documents run when
started by hand, from the Prefect UI or `prefect deployment run`. Before serving, this makes sure
the global concurrency limit wealth-batch exists with one slot, which the flows and the command
line's writes share, so a manual rerun can't overlap a scheduled one (batch_lock.py).
"""

from __future__ import annotations

from prefect import serve
from prefect.schedules import Cron

from wealth_pipeline.batch_lock import ensure_batch_limit
from wealth_pipeline.flows.daily import catch_up, daily_batch, first_run
from wealth_pipeline.flows.documents import ips_documents

SCHEDULE = Cron("0 7 * * 1-5", timezone="America/Denver")


def main() -> None:
    ensure_batch_limit()
    serve(
        catch_up.to_deployment(name="catch_up", schedules=[SCHEDULE]),
        daily_batch.to_deployment(name="daily_batch"),
        first_run.to_deployment(name="first_run"),
        ips_documents.to_deployment(name="ips_documents"),
    )


if __name__ == "__main__":
    main()
