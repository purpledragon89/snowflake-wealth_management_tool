"""Step 11: the batch's choices and the flows' rules, with fake connections. Nothing reaches Snowflake.

- catch_up runs every date after the last complete one, and any gap before it, oldest first.
- Market files and closes already loaded aren't loaded or recorded again.
- Every task keeps no result and no cache, and fetch_market retries 8 times, 30 minutes apart.
"""

import json

import pytest
from synthetic import synthetic_market
from test_snowflake_io import FakeConnection

from wealth_pipeline import batch as batch_module
from wealth_pipeline import delivery, generate, universe
from wealth_pipeline.batch import Batch
from wealth_pipeline.cli import build_parser
from wealth_pipeline.config import Settings


@pytest.fixture
def settings(tmp_path):
    return Settings(_env_file=None, out_dir=tmp_path)


def audit_reply(loaded_paths):
    """A LOAD_AUDIT reply listing LOADED for each asked-for path in loaded_paths."""

    def reply(sql, params):
        asked = json.loads(params[0])
        return [{"file_name": p, "status": "LOADED"} for p in asked if p in loaded_paths] or []

    return reply


def make_batch(settings, calendar, transform=None, ingest=None, market=None):
    return Batch(
        settings,
        ingest or FakeConnection(),
        transform or FakeConnection(),
        calendar=calendar,
        read_market=(lambda conn, first, last: market) if market is not None else batch_module.ledger_module.read_market,
    )


def complete_paths(batch, days):
    return {p for day in days for p in batch.expected_paths(day)}


def test_pending_dates_start_after_the_last_complete_date(settings, calendar):
    probe = make_batch(settings, calendar)
    days = probe.history_days[:6]
    loaded = complete_paths(probe, days[:3])
    batch = make_batch(settings, calendar, transform=FakeConnection({"LOAD_AUDIT": audit_reply(loaded)}))
    assert batch.pending_dates(days[-1]) == days[3:]


def test_pending_dates_include_a_gap_before_the_last_complete_date(settings, calendar):
    probe = make_batch(settings, calendar)
    days = probe.history_days[:6]
    loaded = complete_paths(probe, [days[0], days[1], days[3]])
    batch = make_batch(settings, calendar, transform=FakeConnection({"LOAD_AUDIT": audit_reply(loaded)}))
    assert batch.pending_dates(days[-1]) == [days[2], days[4], days[5]]


def test_a_date_missing_one_file_is_pending(settings, calendar):
    probe = make_batch(settings, calendar)
    day = probe.history_days[0]
    loaded = complete_paths(probe, [day]) - {f"crm/branches/{day}/branches_{day}_v1.json.gz"}
    batch = make_batch(settings, calendar, transform=FakeConnection({"LOAD_AUDIT": audit_reply(loaded)}))
    assert batch.pending_dates(day) == [day]


def test_the_restated_file_is_expected_the_next_business_day(calendar):
    from wealth_pipeline import planted

    arrives = calendar.next_trading_day(planted.RESTATED_DATE)
    v2 = f"custodian/positions/{planted.RESTATED_DATE}/positions_{planted.RESTATED_DATE}_v2.csv.gz"
    assert v2 in generate.expected_paths(arrives, calendar)
    assert v2 not in generate.expected_paths(planted.RESTATED_DATE, calendar)
    assert len(generate.expected_paths(planted.RESTATED_DATE, calendar)) == 9


def test_loaded_market_files_are_not_loaded_again(settings, calendar, monkeypatch):
    probe = make_batch(settings, calendar)
    days = probe.history_days[:3]
    loaded = {p for day in days[:2] for p in batch_module.market_paths(day)}
    batch = make_batch(settings, calendar, transform=FakeConnection({"LOAD_AUDIT": audit_reply(loaded)}))
    asked = []
    monkeypatch.setattr(batch_module.market_load, "load", lambda s, i, t, d, run_id=None: asked.append(list(d)))
    assert batch.load_market(days) == 1
    assert asked == [[days[2]]]


def test_recorded_closes_skip_dbt(settings, calendar, monkeypatch):
    size = len(universe.tickers(settings.universe_file))
    built = FakeConnection({"INFORMATION_SCHEMA.TABLES": [{"tables": 1}], "PRICES_DAILY": [{"closes": size}]})
    batch = make_batch(settings, calendar, transform=built)
    monkeypatch.setattr(batch_module.dbt_runner, "record_closes", lambda *a: pytest.fail("dbt ran for a recorded date"))
    assert batch.record_closes(batch.first_day) == size


def test_closes_count_as_unrecorded_before_dbt_builds_prices_daily(settings, calendar, monkeypatch):
    unbuilt = FakeConnection({"INFORMATION_SCHEMA.TABLES": [{"tables": 0}]})
    batch = make_batch(settings, calendar, transform=unbuilt)
    ran = []
    monkeypatch.setattr(batch_module.dbt_runner, "record_closes", lambda s, t, d: ran.append(d) or 101)
    batch.record_closes(batch.first_day)
    assert ran == [batch.first_day]
    assert not unbuilt.sql_containing("FROM WEALTH.SILVER.PRICES_DAILY")


def test_unrecorded_closes_run_dbt(settings, calendar, monkeypatch):
    built = FakeConnection({"INFORMATION_SCHEMA.TABLES": [{"tables": 1}], "PRICES_DAILY": [{"closes": 0}]})
    batch = make_batch(settings, calendar, transform=built)
    ran = []
    monkeypatch.setattr(batch_module.dbt_runner, "record_closes", lambda s, t, d: ran.append(d) or 101)
    batch.record_closes(batch.first_day)
    assert ran == [batch.first_day]


def test_the_replay_writes_dates_in_order(settings, calendar):
    days = Settings(_env_file=None)
    history = calendar.window(days.history_start, days.history_trading_days)
    market = synthetic_market(calendar, history, universe.tickers(settings.universe_file))
    batch = make_batch(settings, calendar, market=market)
    batch.replay(history[2])
    manifests = batch.write_files(history[2])
    assert {m.source for m in manifests} == set(generate.SOURCES)
    assert all(delivery.is_written(settings.out_dir, m.source, history[2]) for m in manifests)
    batch.replay(history[3])
    with pytest.raises(ValueError, match="oldest first"):
        batch.replay(history[1])
    with pytest.raises(ValueError, match="replay"):
        batch.write_files(history[5])


def test_every_task_keeps_no_result_and_no_cache():
    from prefect.cache_policies import NO_CACHE

    from wealth_pipeline.flows import daily, documents

    tasks = [
        daily.fetch_market, daily.load_market, daily.record_closes, daily.replay, daily.write_files, daily.write_notes,
        daily.load_files, daily.dbt_seed, daily.build_demo_today, daily.write_mappings, documents.upload_statements,
    ]  # fmt: skip
    for task in tasks:
        assert task.persist_result is False, task.name
        assert task.cache_policy is NO_CACHE, task.name
    assert daily.fetch_market.retries == 8
    assert daily.fetch_market.retry_delay_seconds == 1800


def test_the_flows_and_schedule(monkeypatch):
    from wealth_pipeline import batch_lock, serve
    from wealth_pipeline.flows import daily

    assert {daily.daily_batch.name, daily.catch_up.name, daily.first_run.name} == {"daily_batch", "catch_up", "first_run"}
    assert serve.SCHEDULE.cron == "0 7 * * 1-5"
    assert serve.SCHEDULE.timezone == "America/Denver"
    assert batch_lock.BATCH_LIMIT == "wealth-batch"


@pytest.mark.parametrize(
    ("command", "function"),
    [("load-market", "cmd_load_market"), ("run-dates", "cmd_run_dates"), ("notes", "cmd_notes"), ("calls", "cmd_calls")],
)
def test_snowflake_writes_by_hand_take_the_batch_slot(monkeypatch, command, function):
    from contextlib import contextmanager

    from wealth_pipeline import batch_lock, cli

    events = []

    @contextmanager
    def fake_lock():
        events.append("taken")
        yield
        events.append("released")

    monkeypatch.setattr(batch_lock, "command_lock", fake_lock)
    monkeypatch.setattr(cli, function, lambda settings, args: events.append("ran") or 0)
    args = cli.build_parser().parse_args([command, "--start", "2026-03-09"])
    assert args.run(None, args) == 0
    assert events == ["taken", "ran", "released"]


@pytest.mark.parametrize("argv", [["check-market"], ["pending"], ["replay-check"], ["world"], ["fetch-market"]])
def test_reads_and_local_commands_dont_take_the_batch_slot(argv):
    assert not hasattr(build_parser().parse_args(argv).run, "__wrapped__")


@pytest.mark.parametrize(
    ("error", "message"),
    [
        ("PrefectServerUnavailable", "PREFECT_API_URL isn't set"),
        ("BatchBusy", "Another run holds the wealth-batch slot"),
    ],
)
def test_a_write_by_hand_stops_when_it_cant_take_the_slot(monkeypatch, capsys, error, message):
    from contextlib import contextmanager

    from wealth_pipeline import batch_lock

    @contextmanager
    def refused():
        raise getattr(batch_lock, error)(message)
        yield

    monkeypatch.setattr(batch_lock, "command_lock", refused)
    args = build_parser().parse_args(["load-market", "--start", "2026-03-09"])
    assert args.run(None, args) == 3
    assert message in capsys.readouterr().err


def test_a_command_with_no_prefect_api_url_is_refused(monkeypatch):
    from wealth_pipeline import batch_lock

    class NoUrl:
        class api:
            url = None

    monkeypatch.setattr(batch_lock, "get_current_settings", lambda: NoUrl)
    with pytest.raises(batch_lock.PrefectServerUnavailable, match="PREFECT_API_URL isn't set"):
        batch_lock.check_server()


def test_the_command_line_parses_every_command():
    parser = build_parser()
    for argv in (
        ["fetch-market", "--local-only"],
        ["check-market"],
        ["load-market", "--start", "2026-03-09"],
        ["world"],
        ["replay-check", "--through", "2026-04-01"],
        ["run-dates", "--start", "2026-03-09", "--end", "2026-03-11"],
        ["pending"],
        ["ips", "--upload"],
        ["notes-sample", "--models", "a,b"],
        ["notes", "--max-notes", "20"],
        ["calls", "--max-calls", "5"],
        ["serve"],
    ):
        assert callable(parser.parse_args(argv).run)


def test_world_command_writes_the_mappings(settings, capsys):
    from wealth_pipeline.cli import cmd_world

    assert cmd_world(settings, None) == 0
    assert (settings.out_dir / "mappings" / "user_map.csv").is_file()
    assert "run_step2.sh --mappings" in capsys.readouterr().out
