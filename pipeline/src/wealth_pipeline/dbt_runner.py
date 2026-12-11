"""Runs dbt as the transform service, with its settings from pipeline/.env (design plan, Part C).

dbt/profiles.yml reads the account and key path from the environment, so this sets them for the
one dbt command and puts the environment back afterwards. dbt's anonymous usage tracking is off.
"""

from __future__ import annotations

import logging
import os
from collections.abc import Iterator, Sequence
from contextlib import contextmanager
from datetime import date
from typing import TYPE_CHECKING

from wealth_pipeline import snowflake_io, universe
from wealth_pipeline.config import Settings

if TYPE_CHECKING:
    from snowflake.connector import SnowflakeConnection

log = logging.getLogger(__name__)

# What record_closes builds and tests: the two market data staging views and PRICES_DAILY. The
# singular tests on them run too, including the split test and the 40% test (design plan, Part C).
RECORD_CLOSES = ("stg_yahoo__prices", "stg_yahoo__actions", "prices_daily")


class DbtFailed(Exception):
    """A dbt command failed: a model didn't build or a test failed. dbt's log says which."""


class ClosesNotRecorded(Exception):
    """PRICES_DAILY didn't record the date, because a close was missing or not loaded."""


def environment(settings: Settings) -> dict[str, str]:
    if not settings.snowflake_account:
        raise snowflake_io.MissingSetting("SNOWFLAKE_ACCOUNT is empty. Set it in pipeline/.env.")
    if not settings.marketplace_db:
        raise snowflake_io.MissingSetting("MARKETPLACE_DB is empty. Set it in pipeline/.env.")
    return {
        "SNOWFLAKE_ACCOUNT": settings.snowflake_account,
        "SVC_TRANSFORM_KEY": str(settings.svc_transform_key),
        "MARKETPLACE_DB": settings.marketplace_db,
        "DBT_SEND_ANONYMOUS_USAGE_STATS": "false",
        "DO_NOT_TRACK": "1",
    }


@contextmanager
def _environment(values: dict[str, str]) -> Iterator[None]:
    saved = {name: os.environ.get(name) for name in values}
    os.environ.update(values)
    try:
        yield
    finally:
        for name, value in saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value


def run(settings: Settings, args: Sequence[str]) -> None:
    """Runs one dbt command, such as ["build", "--select", "prices_daily"]. Raises DbtFailed if it fails."""
    from dbt.cli.main import dbtRunner  # imported here: dbt is slow to import

    command = [*args, "--project-dir", str(settings.dbt_dir), "--profiles-dir", str(settings.dbt_dir)]
    log.info("dbt %s", " ".join(args))
    with _environment(environment(settings)):
        result = dbtRunner().invoke(command)
    if not result.success:
        raise DbtFailed(f"dbt {' '.join(args)} failed. dbt's output above says which model or test.")


def seed(settings: Settings) -> None:
    run(settings, ["seed"])


def build_demo_today(settings: Settings) -> None:
    run(settings, ["build", "--select", "demo_today"])


def record_closes(settings: Settings, transform: SnowflakeConnection, business_date: date) -> int:
    """Builds and tests PRICES_DAILY through the date, then checks that the date was recorded.

    PRICES_DAILY skips an incomplete date silently, so the count check is what stops the flow.
    """
    run(settings, ["build", "--select", *RECORD_CLOSES, "--vars", f"{{through_date: '{business_date.isoformat()}'}}"])
    expected = len(universe.tickers(settings.universe_file))
    rows = snowflake_io.query(
        transform,
        "SELECT COUNT(*) AS closes FROM WEALTH.SILVER.PRICES_DAILY WHERE business_date = %s",
        (business_date,),
    )
    recorded = rows[0]["closes"] if rows else 0
    if recorded != expected:
        raise ClosesNotRecorded(
            f"PRICES_DAILY has {recorded} of {expected} closes for {business_date}. A ticker's close is missing, "
            "or its file isn't LOADED in the audit."
        )
    return recorded
