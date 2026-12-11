"""The few CRM changes each day (spec, 4; build plan, step 10).

The first history date's files hold every record. Each later day changes about two: a new
email or phone number, a KYC refresh, a risk reassessment, a change of beneficiary, or rarely a
household's name. Each change is the record's full new state, marked upsert.

Two changes are fixed:

- **Dana Whitfield's risk reassessment** on 2026-09-08, the first daily run: score 62 to 58,
  still Moderate Growth. The design plan's CRM sample is this record.
- **A duplicate client,** created by mistake and deleted a few days later, so the snapshots and
  the delete handling have something to show. The delete repeats the full last record.

Like the ledger, the history is a replay from the first date, so any date's changes are the
same however it's reached.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass, replace
from datetime import UTC, date, datetime, time
from random import Random

from wealth_pipeline import rng as rngs
from wealth_pipeline.world.build import FEATURED_CLIENT, SCORE_RANGES
from wealth_pipeline.world.model import Beneficiary, Client, Household, World

CHANGES_PER_DAY = {0: 10, 1: 25, 2: 30, 3: 25, 4: 10}
KINDS = {"email": 15, "phone": 15, "kyc": 25, "risk": 20, "beneficiaries": 20, "household_name": 5}
DANA_REASSESSED = date(2026, 9, 8)
DUPLICATE_DAY_INDEX, DUPLICATE_DELETED_AFTER = 40, 4
CLIENTS, HOUSEHOLDS, ADVISORS, BRANCHES = "clients", "households", "advisors", "branches"


@dataclass(frozen=True)
class Change:
    day: date
    entity: str
    record_id: str
    op: str  # upsert or delete
    kind: str  # what changed, for the notes' recent events
    record: Client | Household
    updated_at: datetime


def first_day_time(day: date) -> datetime:
    """When the first full extract was taken: 06:00 UTC on the first history date."""
    return datetime.combine(day, time(6, 0), tzinfo=UTC)


def _change_time(r: Random, day: date) -> datetime:
    seconds = r.randint(14 * 3600, 23 * 3600 + 59 * 60)
    return datetime.combine(day, time(seconds // 3600, seconds % 3600 // 60, seconds % 60), tzinfo=UTC)


def _pick(r: Random, weights: dict) -> object:
    keys = sorted(weights)
    return r.choices(keys, weights=[weights[k] for k in keys])[0]


class CrmHistory:
    """The CRM's records, replayed from the first history date through any later trading day."""

    def __init__(self, world: World, history_days: Sequence[date]) -> None:
        self.world = world
        self.history_days = list(history_days)
        self.clients: dict[str, Client] = {c.client_id: c for c in world.clients}
        self.households: dict[str, Household] = {h.household_id: h for h in world.households}
        self.day = world.first_day
        self.duplicate_day = self.history_days[DUPLICATE_DAY_INDEX]
        self.duplicate_deleted = self.history_days[DUPLICATE_DAY_INDEX + DUPLICATE_DELETED_AFTER]
        self.duplicate_id = f"CL-{max(int(c.client_id[3:]) for c in world.clients) + 1:06d}"

    def advance(self, day: date) -> list[Change]:
        """Applies one trading day's changes, which must be the next after the last, and returns them."""
        if day <= self.day:
            raise ValueError(f"the CRM history is at {self.day}; {day} isn't after it")
        self.day = day
        r = rngs.rng(self.world.seed, "crm-changes", day)
        changes: list[Change] = []
        touched: set[str] = set()

        if day == DANA_REASSESSED and FEATURED_CLIENT in self.clients:
            dana = replace(self.clients[FEATURED_CLIENT], risk_score=58, risk_assessed_on=day)
            changes.append(self._client_change(dana, "risk", r))
            touched.add(FEATURED_CLIENT)
        if day == self.duplicate_day:
            changes.append(self._duplicate(r))
        if day == self.duplicate_deleted and self.duplicate_id in self.clients:
            gone = self.clients.pop(self.duplicate_id)
            changes.append(Change(day, CLIENTS, gone.client_id, "delete", "duplicate", gone, _change_time(r, day)))

        for _ in range(_pick(r, CHANGES_PER_DAY)):
            kind = _pick(r, KINDS)
            if kind == "household_name":
                household = self.households[r.choice(sorted(self.households))]
                if household.household_id in touched:
                    continue
                touched.add(household.household_id)
                renamed = replace(household, household_name=household.household_name.replace(" Household", " Family"))
                if renamed != household:
                    self.households[household.household_id] = renamed
                    changes.append(Change(day, HOUSEHOLDS, household.household_id, "upsert", kind, renamed, _change_time(r, day)))
                continue
            client_ids = sorted(c for c in self.clients if c != self.duplicate_id and c not in touched)
            client = self.clients[r.choice(client_ids)]
            touched.add(client.client_id)
            changed = self._change_client(client, kind, r, day)
            if changed != client:
                changes.append(self._client_change(changed, kind, r))
        return sorted(changes, key=lambda c: (c.entity, c.updated_at, c.record_id))

    def _client_change(self, client: Client, kind: str, r: Random) -> Change:
        self.clients[client.client_id] = client
        return Change(self.day, CLIENTS, client.client_id, "upsert", kind, client, _change_time(r, self.day))

    def _duplicate(self, r: Random) -> Change:
        """A second record for an existing client, as a CRM user might create by mistake."""
        original = self.clients[r.choice(sorted(c for c in self.clients if c != FEATURED_CLIENT))]
        duplicate = replace(original, client_id=self.duplicate_id, kyc_status="pending", kyc_verified_on=None)
        self.clients[duplicate.client_id] = duplicate
        return Change(self.day, CLIENTS, duplicate.client_id, "upsert", "duplicate", duplicate, _change_time(r, self.day))

    def _change_client(self, client: Client, kind: str, r: Random, day: date) -> Client:
        if kind == "email":
            emails = {c.email for c in self.clients.values()}
            first, last = client.first_name.lower(), "".join(ch for ch in client.last_name.lower() if ch.isalpha())
            for candidate in (f"{first[0]}{last}@example.com", f"{first}{last}@example.com", f"{first}.{last}.{day:%Y}@example.com"):
                if candidate not in emails:
                    return replace(client, email=candidate)
            return client
        if kind == "phone":
            number = f"555-01{r.randint(0, 99):02d}"
            return replace(client, phone_number=number) if number != client.phone_number else client
        if kind == "kyc":
            return replace(client, kyc_status="verified", kyc_verified_on=day)
        if kind == "risk":
            low, high = SCORE_RANGES[client.risk_profile]
            return replace(client, risk_score=r.randint(low, high), risk_assessed_on=day)
        # beneficiaries
        fake = rngs.faker(self.world.seed, "beneficiary-change", client.client_id, day)
        added = Beneficiary(f"{fake.first_name()} {client.last_name}", r.choice(["child", "grandchild", "sibling"]), 0)
        people = [*client.beneficiaries, added][-3:]
        shares = {1: [100], 2: [50, 50], 3: [34, 33, 33]}[len(people)]
        return replace(client, beneficiaries=tuple(replace(b, pct=pct) for b, pct in zip(people, shares, strict=True)))
