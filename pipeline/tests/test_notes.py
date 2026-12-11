"""Step 14: notes and emails, with AI_COMPLETE stubbed. Nothing reaches Snowflake or a model.

The plan is deterministic, every planted PII value lands in its note, and a date already
written locally is never sent to the model again.
"""

import gzip
import json
import re

import pytest
from synthetic import synthetic_market
from test_snowflake_io import FakeConnection

from wealth_pipeline import delivery, planted, universe
from wealth_pipeline.config import Settings
from wealth_pipeline.fees import FeeSchedule
from wealth_pipeline.generate import Generator
from wealth_pipeline.world import load_world
from wealth_pipeline.writers import notes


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
        pairs = list(zip(params[1::2], params[2::2], strict=True))
        rows = []
        for note_id, prompt in pairs:
            channel = re.search(r'channel "([a-z_]+)"', prompt).group(1)
            body = "Talked through the portfolio and next steps."
            if "placeholder" in prompt and include_placeholder:
                body += " She confirmed {{PII}} for the form."
            message = {"channel": channel, "subject": "Checking in" if channel.startswith("email") else "", "body": body}
            details = {"structured_output": [{"raw_message": message, "type": "json"}], "usage": {"total_tokens": 250}}
            rows.append({"prompt_id": note_id, "response": json.dumps(details)})
        return rows

    return reply


def test_the_plan_is_deterministic_and_numbered(world, calendar, days):
    first = notes.plan_notes(world, calendar, days[-1], days[3])
    assert first == notes.plan_notes(world, calendar, days[-1], days[3])
    earlier = sum(len(notes.plan_notes(world, calendar, days[-1], d)) for d in days[:3])
    numbers = sorted(int(p.note_id[3:]) for p in first)
    assert numbers and max(numbers) <= earlier + len(first)
    assert all(p.note_id.startswith("EM-") == (p.channel in notes.EMAIL_CHANNELS) for p in first)
    assert all(world.client(p.client_id).household_id == p.household_id for p in first)


def test_the_history_has_about_1100_notes(world, calendar, days):
    counts = [notes.daily_count(world, days[-1], day) for day in days]
    assert 1_000 <= sum(counts) <= 1_250
    assert 3 <= notes.daily_count(world, days[-1], calendar.next_trading_day(days[-1])) <= 7


def test_about_one_note_in_ten_carries_pii(world, calendar, days):
    plans = [p for day in days[:40] for p in notes.plan_notes(world, calendar, days[-1], day)]
    share = sum(1 for p in plans if p.pii_kind) / len(plans)
    assert 0.05 <= share <= 0.16


def test_prompts_never_hold_identifying_numbers(world, generator, calendar, days):
    for plan in notes.plan_notes(world, calendar, days[-1], days[40]):
        text = notes.prompt(world, plan, notes.recent_events(generator, plan.household_id), notes.household_assets(generator, plan.household_id))
        client = world.client(plan.client_id)
        assert client.tax_id not in text and client.phone_number not in text
        assert not re.search(r"\d{4}-\d{4}-\d{2}", text)
        assert (notes.PLACEHOLDER in text) == bool(plan.pii_kind)


def test_every_planted_value_lands_in_its_note(world, generator, calendar, days):
    conn = FakeConnection({"AI_COMPLETE": model_reply()})
    records, tokens = notes.generate_for_date(conn, "stub-model", generator, calendar, days[-1])
    plans = {p.note_id: p for p in notes.plan_notes(world, calendar, days[-1], days[40])}
    assert tokens == 250 * len(records)
    for record in records:
        assert list(record) == list(notes.RECORD_KEYS)
        plan = plans[record["note_id"]]
        assert notes.PLACEHOLDER not in record["body"]
        if plan.pii_kind:
            value = planted.pii_text(world.seed, plan.note_id, plan.pii_kind, notes.pii_values(world, plan))
            assert value in record["body"]
        assert (record["subject"] is None) == (record["channel"] not in notes.EMAIL_CHANNELS)
    assert conn.sql_containing("USE WAREHOUSE AI_WH") and conn.sql_containing("USE WAREHOUSE TRANSFORM_WH")
    calls = conn.sql_containing("AI_COMPLETE")
    assert len(calls) == -(-len(records) // notes.PROMPTS_PER_QUERY)


def test_a_missing_placeholder_still_gets_its_value(world, generator, calendar, days):
    plan = next(p for day in days for p in notes.plan_notes(world, calendar, days[-1], day) if p.pii_kind == "tax_id")
    record, value = notes.record(world, plan, {"channel": plan.channel, "subject": "", "body": "A routine call."})
    assert value in record["body"]
    assert record["body"].startswith("A routine call. For the file")


def test_pii_formats_vary(world, calendar, days):
    plans = [p for day in days for p in notes.plan_notes(world, calendar, days[-1], day) if p.pii_kind == "tax_id"]
    forms = {planted.pii_text(world.seed, p.note_id, "tax_id", notes.pii_values(world, p)).count("-") for p in plans}
    assert len(forms) > 1


def test_a_written_date_is_never_sent_to_the_model_again(world, generator, calendar, days, tmp_path):
    from wealth_pipeline.batch import Batch

    class Stub(Batch):
        def generator(self):
            return generator

    settings = Settings(_env_file=None, out_dir=tmp_path, notes_model="stub-model")
    transform = FakeConnection({"AI_COMPLETE": model_reply()})
    ingest = FakeConnection({"LIST": []})
    batch = Stub(settings, ingest, transform, calendar=calendar)
    manifest = notes.write_for_date(batch, days[40])
    assert manifest.part == "notes" and manifest.files[0].rows > 0
    with gzip.open(tmp_path / manifest.files[0].stage_path, "rt") as file:
        assert len(file.readlines()) == manifest.files[0].rows
    calls = len(transform.sql_containing("AI_COMPLETE"))
    assert notes.write_for_date(batch, days[40]) == manifest
    assert len(transform.sql_containing("AI_COMPLETE")) == calls
    assert delivery.manifest_path(tmp_path, "crm", days[40], "notes").name == f"{days[40]}_notes.json"


def test_no_model_means_no_notes(generator, calendar, days, tmp_path):
    from wealth_pipeline.batch import Batch

    settings = Settings(_env_file=None, out_dir=tmp_path)
    batch = Batch(settings, FakeConnection(), FakeConnection(), calendar=calendar)
    assert notes.write_for_date(batch, days[40]) is None


def test_the_sql_binds_every_prompt():
    sql = notes.complete_sql(3)
    assert sql.count("%s") == 1 + 3 * 2
    assert "show_details => TRUE" in sql and "'additionalProperties': false" in sql
