"""Client call transcripts, written by AI_COMPLETE as the transform service (spec, 14).

The firm records its advisors' client calls, and the recording system sends a transcript of each,
one JSON record per call, linked to the client and the household's assigned advisor. They're
the firm's own memory of what clients said, searchable alongside the notes and the filings.

They work like the notes (writers/notes.py), and share its model call:

- **The plan is deterministic.** Which households get a call each day, the client, the direction,
  the start time, the length, the call's ID and whether it carries planted PII come from WORLD_SEED.
- **The words aren't,** so a date whose transcripts exist locally is uploaded as it is, and a
  date already on the stage is skipped.

Planted PII (Decision 6): about three calls in ten open with the advisor checking who's calling,
and the client gives a tax ID, account number, phone number or date of birth. The prompt asks for
the placeholder {{PII}} there, and Python puts the value in, so the model never sees it. If the
model leaves the placeholder out, two lines carrying the value open the transcript instead.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass
from datetime import UTC, date, datetime, time
from decimal import Decimal
from typing import TYPE_CHECKING

from wealth_pipeline import delivery, planted, snowflake_io
from wealth_pipeline import rng as rngs
from wealth_pipeline.trading_calendar import TradingCalendar
from wealth_pipeline.world.build import FEATURED_CLIENT, FEATURED_HOUSEHOLD
from wealth_pipeline.world.model import World
from wealth_pipeline.writers import notes

if TYPE_CHECKING:
    from snowflake.connector import SnowflakeConnection

    from wealth_pipeline.batch import Batch
    from wealth_pipeline.generate import Generator

log = logging.getLogger(__name__)

SOURCE, ENTITY, PART = "phone", "calls", "calls"
PLACEHOLDER = notes.PLACEHOLDER
# About 270 over the 126 history days, then about one a day (spec, Source catalog).
CALLS_PER_DAY_HISTORY = {1: 25, 2: 45, 3: 30}
CALLS_PER_DAY_LATER = {0: 25, 1: 50, 2: 25}
DIRECTIONS = {"inbound": 55, "outbound": 45}
MAX_TOKENS = 1500
RECORD_KEYS = (
    "call_id",
    "household_id",
    "client_id",
    "advisor_id",
    "direction",
    "started_at",
    "duration_seconds",
    "transcript",
)
RESPONSE_FORMAT = (
    "{'type': 'json', 'schema': {'type': 'object', 'additionalProperties': false, "
    "'properties': {'transcript': {'type': 'string'}}, 'required': ['transcript']}}"
)
# A call the samples and the demo can count on: Dana Whitfield, about the household's Apple
# position, the first call of this date.
FEATURED_CALL_DATE = date(2026, 9, 2)


@dataclass(frozen=True)
class CallPlan:
    call_id: str
    day: date
    household_id: str
    client_id: str
    advisor_id: str
    direction: str
    started_at: datetime
    duration_seconds: int
    pii_kind: str | None


# ------------------------------------------------------------------------------------------
# The plan
# ------------------------------------------------------------------------------------------


def daily_count(world: World, history_end: date, day: date) -> int:
    weights = CALLS_PER_DAY_HISTORY if day <= history_end else CALLS_PER_DAY_LATER
    return notes.weighted_choice(rngs.rng(world.seed, "calls-count", day), weights)


def plan_calls(world: World, calendar: TradingCalendar, history_end: date, day: date) -> list[CallPlan]:
    """The day's calls. Each CA- ID continues the sequence from the first history date."""
    number = 0
    current = world.first_day
    while current < day:
        number += daily_count(world, history_end, current)
        current = calendar.next_trading_day(current)

    plans = []
    households = sorted(h.household_id for h in world.households)
    for i in range(daily_count(world, history_end, day)):
        r = rngs.rng(world.seed, "call", day, i)
        household = world.household(r.choice(households))
        client = r.choice(world.clients_of(household.household_id))
        direction = notes.weighted_choice(r, DIRECTIONS)
        if day == FEATURED_CALL_DATE and i == 0:
            household, client, direction = world.household(FEATURED_HOUSEHOLD), world.client(FEATURED_CLIENT), "outbound"
        number += 1
        call_id = f"CA-{number:06d}"
        seconds = r.randint(14 * 3600, 22 * 3600)
        started = datetime.combine(day, time(seconds // 3600, seconds % 3600 // 60, seconds % 60), tzinfo=UTC)
        pii = r.choice(planted.PII_KINDS) if planted.call_pii(world.seed, call_id) else None
        plans.append(
            CallPlan(
                call_id,
                day,
                household.household_id,
                client.client_id,
                household.primary_advisor_id,
                direction,
                started,
                r.randint(4 * 60, 25 * 60),
                pii,
            )
        )
    return plans


# ------------------------------------------------------------------------------------------
# Prompts
# ------------------------------------------------------------------------------------------


def prompt(world: World, plan: CallPlan, events: list[str], assets: Decimal) -> str:
    household = world.household(plan.household_id)
    client = world.client(plan.client_id)
    advisor = world.advisor(plan.advisor_id)
    caller = "The client called the advisor." if plan.direction == "inbound" else "The advisor called the client."
    lines = [
        "This is synthetic data for a demo wealth management firm. Every person in it is fictional.",
        f"Write the transcript of a recorded phone call between the advisor, {advisor.name}, and the client, "
        f"{client.first_name} {client.last_name}, about {plan.duration_seconds // 60} minutes long. {caller}",
        f"Household: {household.household_name}, risk profile {household.risk_profile.replace('_', ' ').lower()}, "
        f"about ${round(assets, -4):,.0f} invested.",
        "Topics to draw on: " + ("; ".join(events) if events else "none in particular; this is a routine check-in."),
        "The client should say something specific about what they want or worry about, in their own words.",
        "Return JSON with one field, transcript: 10 to 20 lines, each starting with \"Advisor:\" or \"Client:\", "
        "separated by newlines, with no stage directions or timestamps.",
        "Don't write any account number, tax ID, phone number, date of birth or other identifying number.",
    ]
    if plan.pii_kind:
        lines.append(
            f"Near the start, the advisor checks who they're speaking with, and the client gives their "
            f"{notes.PII_DESCRIPTIONS[plan.pii_kind]}, written as the placeholder {PLACEHOLDER}. "
            f"Write {PLACEHOLDER} exactly, never a value."
        )
    return "\n".join(lines)


# ------------------------------------------------------------------------------------------
# Records and files
# ------------------------------------------------------------------------------------------


def transcript_lines(text: str) -> list[str]:
    """The transcript's lines, each stripped, blank lines dropped."""
    return [" ".join(line.split()) for line in str(text).splitlines() if line.strip()]


def record(world: World, plan: CallPlan, fields: dict) -> tuple[dict, str | None]:
    """The call's JSON record, with its planted PII in place. Returns the record and the PII text."""
    lines = transcript_lines(fields["transcript"])
    pii = None
    if plan.pii_kind:
        pii = planted.pii_text(world.seed, plan.call_id, plan.pii_kind, notes.pii_values(world, plan))
        placed = next((i for i, line in enumerate(lines) if PLACEHOLDER in line), None)
        if placed is not None:
            lines[placed] = lines[placed].replace(PLACEHOLDER, pii, 1)
        else:
            description = notes.PII_DESCRIPTIONS[plan.pii_kind]
            lines = [f"Advisor: Before we start, can you confirm your {description}?", f"Client: Sure, it's {pii}.", *lines]
    values = {
        "call_id": plan.call_id,
        "household_id": plan.household_id,
        "client_id": plan.client_id,
        "advisor_id": plan.advisor_id,
        "direction": plan.direction,
        "started_at": plan.started_at.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "duration_seconds": plan.duration_seconds,
        "transcript": "\n".join(line.replace(PLACEHOLDER, "") for line in lines),
    }
    return {key: values[key] for key in RECORD_KEYS}, pii


def write_calls(out_dir, day: date, records: list[dict]) -> delivery.Manifest:
    path = delivery.stage_path(SOURCE, ENTITY, day, 1, "json.gz")
    delivery.write_atomic(out_dir / path, delivery.jsonl_gz_bytes(sorted(records, key=lambda r: r["call_id"])))
    manifest = delivery.Manifest(SOURCE, day, (delivery.DeliveredFile(path, ENTITY, day, 1, len(records)),), PART)
    delivery.write_manifest(out_dir, manifest)
    return manifest


def generate_for_date(
    conn: SnowflakeConnection, model: str, generator: Generator, calendar: TradingCalendar, history_end: date
) -> tuple[list[dict], int]:
    """The day's transcripts, written by the model. The generator must be at the day."""
    world, day = generator.world, generator.day
    plans = plan_calls(world, calendar, history_end, day)
    prompts = {
        p.call_id: prompt(world, p, notes.recent_events(generator, p.household_id), notes.household_assets(generator, p.household_id))
        for p in plans
    }
    fields, tokens = (
        notes.complete(conn, model, prompts, RESPONSE_FORMAT, MAX_TOKENS, text_field="transcript") if prompts else ({}, 0)
    )
    records = [record(world, p, fields[p.call_id])[0] for p in plans]
    log.info("calls %s: %d written by %s, %d tokens", day, len(records), model, tokens)
    return records, tokens


def write_for_date(batch: Batch, day: date) -> delivery.Manifest | None:
    """The date's calls manifest: the local file if one exists, else new transcripts, else None.

    None when NOTES_MODEL isn't set yet, or when the date's transcripts are on the stage already.
    A day with no calls still gets its file, empty, so the audit shows the day was done.
    """
    settings = batch.settings
    existing = delivery.read_manifest(settings.out_dir, SOURCE, day, PART)
    if existing and delivery.is_written(settings.out_dir, SOURCE, day, PART):
        return existing
    if not settings.notes_model:
        log.info("calls %s: skipped, NOTES_MODEL isn't set (build plan, step 14)", day)
        return None
    path = delivery.stage_path(SOURCE, ENTITY, day, 1, "json.gz")
    if snowflake_io.stage_paths_present(batch.ingest, [path]):
        log.info("calls %s: already on the stage", day)
        return None
    records, _ = generate_for_date(batch.transform, settings.notes_model, batch.generator(), batch.calendar, batch.history_days[-1])
    return write_calls(settings.out_dir, day, records)
