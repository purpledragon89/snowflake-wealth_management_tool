"""Serves the flows to the local Prefect server: `uv run python -m wealth_pipeline.serve` (design plan, Part C).

Nothing is scheduled: each flow runs when started by hand, from the Prefect UI or
`prefect deployment run`. catch_up is the one to run before using or demoing the project; it can
also run without serving, as `uv run wealth catch-up`. Before serving, this makes sure the global
concurrency limit wealth-batch exists with one slot, which the flows and the command line's writes
share, so two runs can't overlap (batch_lock.py).
"""

from __future__ import annotations

from prefect import serve

from wealth_pipeline.batch_lock import ensure_batch_limit
from wealth_pipeline.flows.daily import catch_up, daily_batch, first_run
from wealth_pipeline.flows.documents import ips_documents


def main() -> None:
    ensure_batch_limit()
    serve(
        catch_up.to_deployment(name="catch_up"),
        daily_batch.to_deployment(name="daily_batch"),
        first_run.to_deployment(name="first_run"),
        ips_documents.to_deployment(name="ips_documents"),
    )


if __name__ == "__main__":
    main()
