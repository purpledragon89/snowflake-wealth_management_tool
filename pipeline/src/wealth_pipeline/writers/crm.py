"""The CRM extract: clients, households, advisors and branches as JSON lines (spec, 4).

The first history date's files hold every record. Each later day's files hold only the records
that changed, and a file is written for every entity every day, empty when nothing changed, so a
missing file is never mistaken for a quiet day. Dates are sent in several formats and the risk
profile under several labels (planted.py).
"""

from __future__ import annotations

from collections.abc import Sequence
from datetime import date, datetime

from wealth_pipeline import planted
from wealth_pipeline.sim.crm_changes import ADVISORS, BRANCHES, CLIENTS, HOUSEHOLDS, Change, first_day_time
from wealth_pipeline.world.model import Advisor, Branch, Client, Household, World
from wealth_pipeline.writers.custodian import utc_text

SOURCE = "crm"
ENTITIES = (CLIENTS, HOUSEHOLDS, ADVISORS, BRANCHES)


def client_record(seed: int, client: Client, advisor_id: str, file_date: date, op: str, updated_at: datetime) -> dict:
    cid = client.client_id
    return {
        "client_id": cid,
        "household_id": client.household_id,
        "first_name": client.first_name,
        "last_name": client.last_name,
        "dob": planted.crm_date(seed, cid, "dob", file_date, client.dob),
        "tax_id": client.tax_id,
        "email": client.email,
        "phone_area_code": client.phone_area_code,
        "phone_number": client.phone_number,
        "tax_filing_status": client.tax_filing_status,
        "risk_tolerance": {
            "score": client.risk_score,
            "profile": planted.risk_label(seed, cid, file_date, client.risk_profile),
            "assessed_on": planted.crm_date(seed, cid, "assessed_on", file_date, client.risk_assessed_on),
        },
        "beneficiaries": [{"name": b.name, "relationship": b.relationship, "pct": b.pct} for b in client.beneficiaries],
        "kyc": {
            "status": client.kyc_status,
            "verified_on": planted.crm_date(seed, cid, "verified_on", file_date, client.kyc_verified_on),
        },
        "advisor_id": advisor_id,
        "op": op,
        "updated_at": utc_text(updated_at),
    }


def household_record(household: Household, op: str, updated_at: datetime) -> dict:
    return {
        "household_id": household.household_id,
        "household_name": household.household_name,
        "primary_advisor_id": household.primary_advisor_id,
        "branch_id": household.branch_id,
        "fee_tier": household.fee_tier,
        "op": op,
        "updated_at": utc_text(updated_at),
    }


def advisor_record(seed: int, advisor: Advisor, file_date: date, op: str, updated_at: datetime) -> dict:
    return {
        "advisor_id": advisor.advisor_id,
        "first_name": advisor.first_name,
        "last_name": advisor.last_name,
        "branch_id": advisor.branch_id,
        "hire_date": planted.crm_date(seed, advisor.advisor_id, "hire_date", file_date, advisor.hire_date),
        "op": op,
        "updated_at": utc_text(updated_at),
    }


def branch_record(branch: Branch, op: str, updated_at: datetime) -> dict:
    return {
        "branch_id": branch.branch_id,
        "branch_name": branch.branch_name,
        "city": branch.city,
        "state": branch.state,
        "op": op,
        "updated_at": utc_text(updated_at),
    }


def records(
    world: World, day: date, changes: Sequence[Change] | None, households: dict[str, Household]
) -> dict[str, list[dict]]:
    """Each entity's records for the day: all of them on the first day (changes None), else the changes."""
    seed = world.seed
    if changes is None:
        moment = first_day_time(day)
        return {
            CLIENTS: [
                client_record(seed, c, households[c.household_id].primary_advisor_id, day, "upsert", moment) for c in world.clients
            ],
            HOUSEHOLDS: [household_record(h, "upsert", moment) for h in world.households],
            ADVISORS: [advisor_record(seed, a, day, "upsert", moment) for a in world.advisors],
            BRANCHES: [branch_record(b, "upsert", moment) for b in world.branches],
        }
    found: dict[str, list[dict]] = {entity: [] for entity in ENTITIES}
    for change in changes:
        if change.entity == CLIENTS:
            client = change.record
            advisor_id = households[client.household_id].primary_advisor_id
            found[CLIENTS].append(client_record(seed, client, advisor_id, day, change.op, change.updated_at))
        elif change.entity == HOUSEHOLDS:
            found[HOUSEHOLDS].append(household_record(change.record, change.op, change.updated_at))
    return found
