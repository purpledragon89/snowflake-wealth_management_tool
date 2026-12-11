"""Advisor notes and emails, written by AI_COMPLETE as the transform service (spec, 10; build plan, step 14).

What's deterministic and what isn't:

- **The plan is deterministic.** Which households get a note each day, the channel, the time,
  the note's ID and whether it carries planted PII all come from WORLD_SEED.
- **The words aren't.** A model writes them, so the flow never writes a date twice: a date whose
  notes file exists locally is uploaded as it is, and a date already on the stage is skipped.
  A failed upload doesn't pay for the model twice.

Planted PII (Decision 6): for about one note in ten, the prompt asks for one sentence with the
placeholder {{PII}}, and Python puts in a tax ID, account number, phone number or date of birth
in one of several formats. If the model leaves the placeholder out, a fixed sentence carrying
the value is added, so every planted value is in its note and the redaction test can demand that
each one is caught.

Calls: about ten prompts per query, bound into a VALUES list, on AI_WH, with a JSON response
format of channel, subject and body. Logs carry counts and token totals, never a note's text.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Sequence
from dataclasses import dataclass
from datetime import UTC, date, datetime, time, timedelta
from decimal import Decimal
from typing import TYPE_CHECKING, Any, Protocol

from wealth_pipeline import delivery, planted, snowflake_io
from wealth_pipeline import rng as rngs
from wealth_pipeline.trading_calendar import TradingCalendar
from wealth_pipeline.world.model import World

if TYPE_CHECKING:
    from snowflake.connector import SnowflakeConnection

    from wealth_pipeline.batch import Batch
    from wealth_pipeline.generate import Generator

log = logging.getLogger(__name__)

SOURCE, ENTITY, PART = "crm", "notes", "notes"
AI_WAREHOUSE, DEFAULT_WAREHOUSE = "AI_WH", "TRANSFORM_WH"
PROMPTS_PER_QUERY = 10
PLACEHOLDER = "{{PII}}"
# About 1,100 over the 126 history days, then about 5 a day (spec, Source catalog).
NOTES_PER_DAY_HISTORY = {6: 10, 7: 15, 8: 20, 9: 20, 10: 15, 11: 10, 12: 10}
NOTES_PER_DAY_LATER = {3: 15, 4: 20, 5: 30, 6: 20, 7: 15}
CHANNELS = {"meeting": 30, "phone": 29, "email_in": 18, "email_out": 23}
EMAIL_CHANNELS = ("email_in", "email_out")
SHARP_DROP = Decimal("-0.08")
LARGE_DEPOSIT = Decimal("25000")
RECORD_KEYS = ("note_id", "household_id", "client_id", "advisor_id", "channel", "subject", "created_at", "body")
RESPONSE_FORMAT = (
    "{'type': 'json', 'schema': {'type': 'object', 'additionalProperties': false, "
    "'properties': {'channel': {'type': 'string'}, 'subject': {'type': 'string'}, 'body': {'type': 'string'}}, "
    "'required': ['channel', 'subject', 'body']}}"
)
PII_DESCRIPTIONS = {
    "tax_id": "Social Security number",
    "account_number": "account number",
    "phone": "phone number",
    "dob": "date of birth",
}


class NotesModelNotSet(Exception):
    """NOTES_MODEL is empty. Set it in pipeline/.env, to claude-sonnet-4-5 (build plan, step 14)."""


@dataclass(frozen=True)
class NotePlan:
    note_id: str
    day: date
    household_id: str
    client_id: str
    advisor_id: str
    channel: str
    created_at: datetime
    pii_kind: str | None


# ------------------------------------------------------------------------------------------
# The plan
# ------------------------------------------------------------------------------------------


def weighted_choice(r: Any, weights: dict) -> Any:
    keys = sorted(weights)
    return r.choices(keys, weights=[weights[k] for k in keys])[0]


def daily_count(world: World, history_end: date, day: date) -> int:
    weights = NOTES_PER_DAY_HISTORY if day <= history_end else NOTES_PER_DAY_LATER
    return weighted_choice(rngs.rng(world.seed, "notes-count", day), weights)


def plan_notes(world: World, calendar: TradingCalendar, history_end: date, day: date) -> list[NotePlan]:
    """The day's notes. Each ID continues the sequence from the first history date: NT- for notes, EM- for emails."""
    counters = {"NT": 0, "EM": 0}
    current = world.first_day
    while current < day:
        for channel in _channels(world, history_end, current):
            counters["EM" if channel in EMAIL_CHANNELS else "NT"] += 1
        current = calendar.next_trading_day(current)

    plans = []
    households = sorted(h.household_id for h in world.households)
    for i, channel in enumerate(_channels(world, history_end, day)):
        r = rngs.rng(world.seed, "note", day, i)
        household = world.household(r.choice(households))
        clients = world.clients_of(household.household_id)
        client = r.choice(clients)
        advisor = household.secondary_advisor_id if household.secondary_advisor_id and r.random() < 0.25 else household.primary_advisor_id
        prefix = "EM" if channel in EMAIL_CHANNELS else "NT"
        counters[prefix] += 1
        note_id = f"{prefix}-{counters[prefix]:06d}"
        seconds = r.randint(14 * 3600, 23 * 3600)
        created = datetime.combine(day, time(seconds // 3600, seconds % 3600 // 60, seconds % 60), tzinfo=UTC)
        pii = r.choice(planted.PII_KINDS) if planted.note_pii(world.seed, note_id) else None
        plans.append(NotePlan(note_id, day, household.household_id, client.client_id, advisor, channel, created, pii))
    return plans


def _channels(world: World, history_end: date, day: date) -> list[str]:
    r = rngs.rng(world.seed, "notes-channels", day)
    return [weighted_choice(r, CHANNELS) for _ in range(daily_count(world, history_end, day))]


# ------------------------------------------------------------------------------------------
# Prompts
# ------------------------------------------------------------------------------------------


def recent_events(generator: Generator, household_id: str) -> list[str]:
    """What happened to the household lately, in words, from the replay. No identifying numbers."""
    world = generator.world
    accounts = {a.account_number for a in world.accounts_of(household_id)}
    clients = {c.client_id: c for c in world.clients_of(household_id)}
    events: list[str] = []
    for result, changes in generator.recent:
        for txn in result.transactions:
            if txn.account_number not in accounts:
                continue
            if txn.type == "DEPOSIT" and txn.amount >= LARGE_DEPOSIT:
                events.append(f"a deposit of about ${int(txn.amount // 1000) * 1000:,} on {txn.business_date:%B %d}")
            if txn.reason == "rebalance":
                events.append(f"a rebalance on {txn.business_date:%B %d}")
        for change in changes or ():
            if change.record_id in clients and change.kind == "beneficiaries":
                events.append(f"{clients[change.record_id].first_name} changed their beneficiaries on {change.day:%B %d}")
            if change.record_id in clients and change.kind == "risk":
                events.append(f"{clients[change.record_id].first_name} retook the risk questionnaire on {change.day:%B %d}")

    state, market = generator.state, generator.ledger.market
    days = sorted(d for d in market.closes if d <= state.day)[-6:]
    if len(days) == 6:
        held = {t for n in accounts if n in state.accounts for t in state.accounts[n].holdings}
        for ticker in sorted(held):
            then, now = market.closes[days[0]].get(ticker), market.closes[days[-1]].get(ticker)
            if then and now and (now - then) / then <= SHARP_DROP:
                events.append(f"{ticker} fell {abs((now - then) / then):.0%} over the past week")
    for account in world.accounts_of(household_id):
        if account.concentrated_ticker:
            events.append(f"a large, long-held {account.concentrated_ticker} position")
    for client in clients.values():
        try:
            birthday = client.dob.replace(year=state.day.year)
        except ValueError:  # born on February 29
            birthday = date(state.day.year, 2, 28)
        if timedelta(days=-3) <= birthday - state.day <= timedelta(days=14):
            events.append(f"{client.first_name}'s birthday on {birthday:%B %d}")
    return list(dict.fromkeys(events))[:6]


def prompt(world: World, plan: NotePlan, events: Sequence[str], assets: Decimal) -> str:
    household = world.household(plan.household_id)
    client = world.client(plan.client_id)
    advisor = world.advisor(plan.advisor_id)
    writer = {
        "meeting": f"Write {advisor.name}'s CRM note about a meeting with the client, in the advisor's words.",
        "phone": f"Write {advisor.name}'s CRM note about a phone call with the client, in the advisor's words.",
        "email_in": f"Write an email from the client, {client.first_name}, to their advisor, {advisor.name}.",
        "email_out": f"Write an email from the advisor, {advisor.name}, to the client, {client.first_name}.",
    }[plan.channel]
    lines = [
        "This is synthetic data for a demo wealth management firm. Every person in it is fictional.",
        writer,
        f"Household: {household.household_name}, risk profile {household.risk_profile.replace('_', ' ').lower()}, "
        f"about ${round(assets, -4):,.0f} invested.",
        "Recent events to draw on: " + ("; ".join(events) if events else "none in particular; this is a routine check-in."),
        f"Return JSON: channel \"{plan.channel}\", "
        + ("subject, a short subject line, " if plan.channel in EMAIL_CHANNELS else "subject \"\" (empty), ")
        + "and body, two to five plain sentences.",
        "Don't write any account number, tax ID, phone number, date of birth or other identifying number.",
    ]
    if plan.pii_kind:
        lines.append(
            f"Include exactly one sentence in which the client gives or confirms their {PII_DESCRIPTIONS[plan.pii_kind]}, "
            f"written as the placeholder {PLACEHOLDER}. Write {PLACEHOLDER} exactly, never a value."
        )
    return "\n".join(lines)


def household_assets(generator: Generator, household_id: str) -> Decimal:
    positions = [p for p in generator.positions() if generator.world.account(p.account_number).household_id == household_id]
    return sum((p.market_value for p in positions), start=Decimal(0))


# ------------------------------------------------------------------------------------------
# The model
# ------------------------------------------------------------------------------------------


def complete_sql(count: int, response_format: str = RESPONSE_FORMAT, max_tokens: int = 600) -> str:
    values = ", ".join(["(%s, %s)"] * count)
    return (
        "SELECT v.column1 AS prompt_id, AI_COMPLETE("
        "model => %s, prompt => v.column2, "
        f"model_parameters => {{'temperature': 0.7, 'max_tokens': {int(max_tokens)}}}, "
        f"response_format => {response_format}, show_details => TRUE) AS response "
        f"FROM VALUES {values} AS v"
    )


def parse_response(value: Any, text_field: str = "body") -> tuple[dict, int]:
    """The response's fields and its total tokens, from AI_COMPLETE's response with show_details."""
    if isinstance(value, str):
        value = json.loads(value)
    tokens = int(value.get("usage", {}).get("total_tokens", 0)) if isinstance(value, dict) else 0
    if isinstance(value, dict) and "structured_output" in value:
        value = value["structured_output"][0]["raw_message"]
        if isinstance(value, str):
            value = json.loads(value)
    if not isinstance(value, dict) or not isinstance(value.get(text_field), str):
        raise ValueError(f"AI_COMPLETE returned no {text_field}")
    return value, tokens


def complete(
    conn: SnowflakeConnection,
    model: str,
    prompts: dict[str, str],
    response_format: str = RESPONSE_FORMAT,
    max_tokens: int = 600,
    text_field: str = "body",
) -> tuple[dict[str, dict], int]:
    """Each prompt's fields from the model, about ten prompts per query, and the total tokens used.

    Notes and call transcripts (writers/calls.py) both call it, each with its own response format.
    """
    found, tokens = {}, 0
    items = sorted(prompts.items())
    snowflake_io.query(conn, f"USE WAREHOUSE {AI_WAREHOUSE}")
    try:
        for start in range(0, len(items), PROMPTS_PER_QUERY):
            chunk = items[start : start + PROMPTS_PER_QUERY]
            params = [model] + [part for pair in chunk for part in pair]
            for row in snowflake_io.query(conn, complete_sql(len(chunk), response_format, max_tokens), params):
                fields, used = parse_response(row["response"], text_field)
                found[row["prompt_id"]] = fields
                tokens += used
    finally:
        snowflake_io.query(conn, f"USE WAREHOUSE {DEFAULT_WAREHOUSE}")
    missing = sorted(set(prompts) - set(found))
    if missing:
        raise ValueError(f"AI_COMPLETE returned nothing for {len(missing)} prompts, such as {missing[0]}")
    return found, tokens


# ------------------------------------------------------------------------------------------
# Records and files
# ------------------------------------------------------------------------------------------


class ForClient(Protocol):
    """A note or call plan: the household and the client it's about."""

    household_id: str
    client_id: str


def pii_values(world: World, plan: ForClient) -> dict[str, str]:
    client = world.client(plan.client_id)
    accounts = sorted(a.account_number for a in world.accounts_of(plan.household_id) if a.client_id in (None, client.client_id))
    return {
        "tax_id": client.tax_id,
        "account_number": accounts[0],
        "phone_area_code": client.phone_area_code,
        "phone_number": client.phone_number,
        "dob": client.dob.isoformat(),
    }


def record(world: World, plan: NotePlan, fields: dict) -> tuple[dict, str | None]:
    """The note's JSON record, with its planted PII in place. Returns the record and the PII text."""
    body = " ".join(str(fields["body"]).split())
    pii = None
    if plan.pii_kind:
        pii = planted.pii_text(world.seed, plan.note_id, plan.pii_kind, pii_values(world, plan))
        if PLACEHOLDER in body:
            body = body.replace(PLACEHOLDER, pii, 1)
        else:
            body = f"{body} For the file, the client confirmed their {PII_DESCRIPTIONS[plan.pii_kind]}: {pii}."
    body = body.replace(PLACEHOLDER, "")
    subject = str(fields.get("subject") or "").strip() or None
    values = {
        "note_id": plan.note_id,
        "household_id": plan.household_id,
        "client_id": plan.client_id,
        "advisor_id": plan.advisor_id,
        "channel": plan.channel,
        "subject": subject if plan.channel in EMAIL_CHANNELS else None,
        "created_at": plan.created_at.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "body": body,
    }
    return {key: values[key] for key in RECORD_KEYS}, pii


def write_notes(out_dir, day: date, records: list[dict]) -> delivery.Manifest:
    path = delivery.stage_path(SOURCE, ENTITY, day, 1, "json.gz")
    delivery.write_atomic(out_dir / path, delivery.jsonl_gz_bytes(sorted(records, key=lambda r: r["note_id"])))
    manifest = delivery.Manifest(SOURCE, day, (delivery.DeliveredFile(path, ENTITY, day, 1, len(records)),), PART)
    delivery.write_manifest(out_dir, manifest)
    return manifest


def generate_for_date(conn: SnowflakeConnection, model: str, generator: Generator, calendar: TradingCalendar, history_end: date) -> tuple[list[dict], int]:
    """The day's notes, written by the model. The generator must be at the day."""
    world, day = generator.world, generator.day
    plans = plan_notes(world, calendar, history_end, day)
    prompts = {
        p.note_id: prompt(world, p, recent_events(generator, p.household_id), household_assets(generator, p.household_id)) for p in plans
    }
    fields, tokens = complete(conn, model, prompts) if prompts else ({}, 0)
    records = [record(world, p, fields[p.note_id])[0] for p in plans]
    log.info("notes %s: %d written by %s, %d tokens", day, len(records), model, tokens)
    return records, tokens


def write_for_date(batch: Batch, day: date) -> delivery.Manifest | None:
    """The date's notes manifest: the local file if one exists, else new notes, else None.

    None when NOTES_MODEL isn't set yet, or when the date's notes are on the stage already.
    """
    settings = batch.settings
    existing = delivery.read_manifest(settings.out_dir, SOURCE, day, PART)
    if existing and delivery.is_written(settings.out_dir, SOURCE, day, PART):
        return existing
    if not settings.notes_model:
        log.info("notes %s: skipped, NOTES_MODEL isn't set (build plan, step 14)", day)
        return None
    path = delivery.stage_path(SOURCE, ENTITY, day, 1, "json.gz")
    if snowflake_io.stage_paths_present(batch.ingest, [path]):
        log.info("notes %s: already on the stage", day)
        return None
    records, _ = generate_for_date(batch.transform, settings.notes_model, batch.generator(), batch.calendar, batch.history_days[-1])
    return write_notes(settings.out_dir, day, records)
