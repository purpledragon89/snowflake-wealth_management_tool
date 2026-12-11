"""Client call transcripts, with AI_COMPLETE stubbed. Nothing reaches Snowflake or a model.

The plan is deterministic and links each call to its client and the household's assigned advisor,
every planted PII value lands in its transcript, and a date already written locally is never sent
to the model again.
"""

import gzip
import json
import re
from datetime import date

import pytest
from synthetic import synthetic_market
from test_snowflake_io import FakeConnection

from wealth_pipeline import delivery, planted, snowflake_io, universe
from wealth_pipeline.config import Settings
from wealth_pipeline.fees import FeeSchedule
from wealth_pipeline.generate import Generator
from wealth_pipeline.world import load_world
from wealth_pipeline.writers import calls, notes


@pytest.fixture(scope="module")
def settings():
    return Settings(_env_file=None)


@pytest.fixture(scope="module")
def days(settings, calendar):
    return calendar.window(settings.history_start, settings.history_trading_days)


@pytest.fixture(scope="module")
def world(settings, calendar):
    return load_world(settings, calendar)


@pytest.fixture(scope="module")
def generator(world, settings, calendar, days):
    market = synthetic_market(calendar, days, universe.tickers(settings.universe_file))
    generator = Generator(world, market, calendar, FeeSchedule.from_file(settings.fee_schedule_file), days)
    generator.advance_to(days[40])
    return generator


def model_reply(include_placeholder=True):
    """A stub AI_COMPLETE: answers every prompt in the VALUES list with show_details' shape."""

    def reply(sql, params):
        rows = []
        for call_id, prompt in zip(params[1::2], params[2::2], strict=True):
            lines = ["Advisor: Thanks for calling.", "", "Client:   I wanted to ask about the portfolio. "]
            if "placeholder" in prompt and include_placeholder:
                lines.insert(1, "Client: It's {{PII}}.")
            message = {"transcript": "\n".join(lines)}
            details = {"structured_output": [{"raw_message": message, "type": "json"}], "usage": {"total_tokens": 900}}
            rows.append({"prompt_id": call_id, "response": json.dumps(details)})
        return rows

    return reply


def all_plans(world, calendar, days):
    return [p for day in days for p in calls.plan_calls(world, calendar, days[-1], day)]


def test_the_plan_is_deterministic_numbered_and_linked(world, calendar, days):
    first = calls.plan_calls(world, calendar, days[-1], days[3])
    assert first == calls.plan_calls(world, calendar, days[-1], days[3])
    plans = all_plans(world, calendar, days)
    assert [p.call_id for p in plans] == [f"CA-{n:06d}" for n in range(1, len(plans) + 1)]
    for plan in plans:
        household = world.household(plan.household_id)
        assert world.client(plan.client_id).household_id == plan.household_id
        assert plan.advisor_id == household.primary_advisor_id
        assert 240 <= plan.duration_seconds <= 1500
        assert plan.direction in calls.DIRECTIONS


def test_the_history_has_about_270_calls_then_about_one_a_day(world, calendar, days):
    assert 220 <= sum(calls.daily_count(world, days[-1], day) for day in days) <= 300
    later = calendar.trading_days(calendar.next_trading_day(days[-1]), date(2026, 12, 31))
    assert 0.8 <= sum(calls.daily_count(world, days[-1], day) for day in later) / len(later) <= 1.2


def test_about_three_calls_in_ten_carry_pii(world, calendar, days):
    plans = all_plans(world, calendar, days)
    assert 0.2 <= sum(1 for p in plans if p.pii_kind) / len(plans) <= 0.4


def test_the_featured_call_is_dana_whitfield_with_her_advisor(world, calendar, days):
    assert calls.FEATURED_CALL_DATE in days
    plan = calls.plan_calls(world, calendar, days[-1], calls.FEATURED_CALL_DATE)[0]
    assert (plan.household_id, plan.client_id, plan.advisor_id, plan.direction) == ("HH-00045", "CL-000123", "ADV-007", "outbound")


def test_prompts_never_hold_identifying_numbers(world, generator, calendar, days):
    for plan in calls.plan_calls(world, calendar, days[-1], days[40]):
        text = calls.prompt(world, plan, notes.recent_events(generator, plan.household_id), notes.household_assets(generator, plan.household_id))
        client = world.client(plan.client_id)
        assert client.tax_id not in text and client.phone_number not in text
        assert not re.search(r"\d{4}-\d{4}-\d{2}", text)
        assert (calls.PLACEHOLDER in text) == bool(plan.pii_kind)


def test_every_planted_value_lands_in_its_transcript(world, generator, calendar, days):
    conn = FakeConnection({"AI_COMPLETE": model_reply()})
    records, tokens = calls.generate_for_date(conn, "stub-model", generator, calendar, days[-1])
    plans = {p.call_id: p for p in calls.plan_calls(world, calendar, days[-1], days[40])}
    assert records and tokens == 900 * len(records)
    for record in records:
        assert list(record) == list(calls.RECORD_KEYS)
        plan = plans[record["call_id"]]
        assert calls.PLACEHOLDER not in record["transcript"]
        assert all(line.startswith(("Advisor: ", "Client: ")) for line in record["transcript"].split("\n"))
        if plan.pii_kind:
            value = planted.pii_text(world.seed, plan.call_id, plan.pii_kind, notes.pii_values(world, plan))
            assert value in record["transcript"]
    sql = conn.sql_containing("AI_COMPLETE")[0]
    assert "'transcript'" in sql and "'max_tokens': 1500" in sql


def test_a_missing_placeholder_still_gets_its_value(world, calendar, days):
    plan = next(p for p in all_plans(world, calendar, days) if p.pii_kind == "dob")
    record, value = calls.record(world, plan, {"transcript": "Advisor: Hello.\nClient: Hi."})
    lines = record["transcript"].split("\n")
    assert lines[0] == "Advisor: Before we start, can you confirm your date of birth?"
    assert lines[1] == f"Client: Sure, it's {value}."
    assert lines[2:] == ["Advisor: Hello.", "Client: Hi."]


def test_a_written_date_is_never_sent_to_the_model_again(generator, calendar, days, tmp_path):
    from wealth_pipeline.batch import Batch

    class Stub(Batch):
        def generator(self):
            return generator

    settings = Settings(_env_file=None, out_dir=tmp_path, notes_model="stub-model")
    transform = FakeConnection({"AI_COMPLETE": model_reply()})
    batch = Stub(settings, FakeConnection({"LIST": []}), transform, calendar=calendar)
    manifest = calls.write_for_date(batch, days[40])
    assert (manifest.source, manifest.part) == ("phone", "calls")
    assert manifest.files[0].stage_path == f"phone/calls/{days[40]}/calls_{days[40]}_v1.json.gz"
    assert snowflake_io.STAGE_PATH.fullmatch(manifest.files[0].stage_path)
    assert snowflake_io.TARGETS[("phone", "calls")].table == "PHONE_CALLS"
    with gzip.open(tmp_path / manifest.files[0].stage_path, "rt") as file:
        assert len(file.readlines()) == manifest.files[0].rows
    sent = len(transform.sql_containing("AI_COMPLETE"))
    assert calls.write_for_date(batch, days[40]) == manifest
    assert len(transform.sql_containing("AI_COMPLETE")) == sent


def test_no_model_means_no_calls(calendar, days, tmp_path):
    from wealth_pipeline.batch import Batch

    batch = Batch(Settings(_env_file=None, out_dir=tmp_path), FakeConnection(), FakeConnection(), calendar=calendar)
    assert calls.write_for_date(batch, days[40]) is None
