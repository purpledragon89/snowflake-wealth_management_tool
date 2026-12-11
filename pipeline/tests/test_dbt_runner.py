"""The dbt commands the flow runs, with dbt and Snowflake stubbed."""

from datetime import date

from wealth_pipeline import dbt_runner
from wealth_pipeline.config import Settings


def test_record_closes_builds_the_price_models_and_skips_after_load_tests(monkeypatch):
    commands = []
    monkeypatch.setattr(dbt_runner, "run", lambda settings, args: commands.append(list(args)))
    monkeypatch.setattr(dbt_runner.universe, "tickers", lambda path: ["AAPL", "SPY"])
    monkeypatch.setattr(dbt_runner.snowflake_io, "query", lambda *a: [{"closes": 2}])

    assert dbt_runner.record_closes(Settings(_env_file=None), None, date(2026, 9, 8)) == 2
    assert commands == [
        [
            "build", "--select", "stg_yahoo__prices", "stg_yahoo__actions", "prices_daily",
            "--exclude", "tag:after_load",
            "--vars", "{through_date: '2026-09-08'}",
        ]
    ]


def test_build_warehouse_builds_everything_but_the_seeds_through_the_date(monkeypatch):
    commands = []
    monkeypatch.setattr(dbt_runner, "run", lambda settings, args: commands.append(list(args)))

    dbt_runner.build_warehouse(Settings(_env_file=None), date(2026, 9, 8))
    assert commands == [["build", "--exclude", "resource_type:seed", "--vars", "{through_date: '2026-09-08'}"]]
