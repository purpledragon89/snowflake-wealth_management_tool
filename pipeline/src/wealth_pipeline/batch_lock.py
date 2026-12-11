"""The wealth-batch slot: one batch run at a time, whether a served flow or the command line runs it.

daily_batch, catch_up and first_run hold the slot while they write. So do the commands that write
to Snowflake: load-market, run-dates, notes and calls. Two writers at once could each load the same
file and write two LOADED audit rows for it, or append a date's closes to PRICES_DAILY twice.

The slot is a Prefect global concurrency limit of one, on the local Prefect server, so the
commands that take it need the server running at PREFECT_API_URL, as the served flows do.
"""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager

from prefect.client.orchestration import get_client
from prefect.client.schemas.actions import GlobalConcurrencyLimitCreate, GlobalConcurrencyLimitUpdate
from prefect.concurrency.asyncio import AcquireConcurrencySlotTimeoutError
from prefect.concurrency.sync import concurrency
from prefect.exceptions import ObjectNotFound
from prefect.settings import get_current_settings

BATCH_LIMIT = "wealth-batch"
# A command doesn't queue behind a served flow, which can run for an hour on a first run.
COMMAND_WAIT_SECONDS = 10


class PrefectServerUnavailable(Exception):
    """PREFECT_API_URL isn't set, or nothing answers there."""


class BatchBusy(Exception):
    """A served flow, or another command, holds the wealth-batch slot."""


def ensure_batch_limit() -> None:
    """Creates wealth-batch with one slot, or sets it back to one slot and active."""
    with get_client(sync_client=True) as client:
        try:
            client.read_global_concurrency_limit_by_name(BATCH_LIMIT)
        except ObjectNotFound:
            client.create_global_concurrency_limit(GlobalConcurrencyLimitCreate(name=BATCH_LIMIT, limit=1))
            return
        client.update_global_concurrency_limit(BATCH_LIMIT, GlobalConcurrencyLimitUpdate(limit=1, active=True))


@contextmanager
def batch_lock(timeout_seconds: float | None = None) -> Iterator[None]:
    """Holds the slot. strict: a missing limit is an error, not a free pass."""
    with concurrency(BATCH_LIMIT, occupy=1, timeout_seconds=timeout_seconds, strict=True):
        yield


def check_server() -> str:
    """The server's URL, once it has answered. Without PREFECT_API_URL, Prefect would start a
    temporary server of its own, whose slot no served flow shares, so that's an error too."""
    url = get_current_settings().api.url
    if not url:
        raise PrefectServerUnavailable(
            "PREFECT_API_URL isn't set. Run: uv run prefect config set PREFECT_API_URL=http://127.0.0.1:4200/api"
        )
    with get_client(sync_client=True) as client:
        error = client.api_healthcheck()
    if error is not None:
        raise PrefectServerUnavailable(
            f"The Prefect server at {url} doesn't answer ({type(error).__name__}). Start it with: uv run prefect server start"
        )
    return url


@contextmanager
def command_lock() -> Iterator[None]:
    """For a command run by hand: checks the server, makes sure the limit exists, and takes the
    slot, giving up after COMMAND_WAIT_SECONDS instead of waiting behind a served flow."""
    check_server()
    ensure_batch_limit()
    try:
        with batch_lock(timeout_seconds=COMMAND_WAIT_SECONDS):
            yield
    except AcquireConcurrencySlotTimeoutError as error:
        raise BatchBusy(
            f"Another run holds the {BATCH_LIMIT} slot. Wait for it to finish; the Prefect UI shows which flow is running."
        ) from error
