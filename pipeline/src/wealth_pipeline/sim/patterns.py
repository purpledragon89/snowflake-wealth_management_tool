"""Suspicious-activity patterns and their decoys (spec, 11; build plan, step 10).

The patterns are planted in the transaction history first, as scheduled deposits and
withdrawals the ledger replays; the flags that point at them come after.

| Pattern | Planted transactions | Flags |
|---|---|---|
| STRUCTURING | 3 or 4 MONEY_ORDER deposits into one account, each $9,000 to $9,900, within five business days | 4 |
| RAPID_MOVEMENT | A WIRE deposit of at least $150,000, then a WIRE withdrawal of at least 90% of it within three business days, with no trades between | 3 |
| Decoy | A WIRE deposit of at least $150,000, invested the next trading day | Not flagged, 2 |

A flag arrives the business day after the pattern's last transaction. One structuring account
belongs to a household of Advisor A, so the demo can show the advisor can't see the flag.

Random deposits never look like a pattern: no random money order reaches $3,000 and no random
wire reaches $150,000 (sim/ledger.py). Each pattern account is reserved from five trading days
before its first transaction to five after its last, so no random flow lands inside the window.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from datetime import date
from decimal import Decimal

from wealth_pipeline import rng as rngs
from wealth_pipeline.sim.ledger import DEPOSIT, WITHDRAWAL, Schedule, ScheduledFlow
from wealth_pipeline.world.build import ADVISOR_A, FEATURED_HOUSEHOLD
from wealth_pipeline.world.model import World

STRUCTURING, RAPID_MOVEMENT, DECOY = "STRUCTURING", "RAPID_MOVEMENT", "DECOY"
COUNTS = {STRUCTURING: 4, RAPID_MOVEMENT: 3, DECOY: 2}
STRUCTURING_RANGE = (Decimal("9000"), Decimal("9900"))
STRUCTURING_DAYS = 5
LARGE_WIRE = Decimal("150000")
RAPID_DAYS = 3
RETURNED_SHARE = Decimal("0.90")
RESERVE_MARGIN = 5
ELIGIBLE_TYPES = ("TAXABLE", "JOINT", "TRUST")


@dataclass(frozen=True)
class PlannedPattern:
    key: str  # such as STRUCTURING-1, the tag on its transactions
    pattern: str
    account_number: str
    household_id: str
    flows: tuple[ScheduledFlow, ...]
    detected_on: date | None  # the flag's date; None for a decoy


@dataclass(frozen=True)
class PatternPlan:
    patterns: tuple[PlannedPattern, ...]
    schedule: Schedule

    def flagged(self) -> list[PlannedPattern]:
        """The flagged patterns, in flag order: by detection date, then key."""
        flagged = [p for p in self.patterns if p.detected_on is not None]
        return sorted(flagged, key=lambda p: (p.detected_on, p.key))

    def flag_ids(self) -> dict[str, str]:
        return {p.key: f"FL-{n:04d}" for n, p in enumerate(self.flagged(), start=1)}


def plan_patterns(world: World, days: Sequence[date]) -> PatternPlan:
    """Picks the pattern accounts and dates from WORLD_SEED. days are the history's trading days."""
    days = list(days)
    r = rngs.rng(world.seed, "patterns")
    candidates = [
        a
        for a in world.accounts
        if a.account_type in ELIGIBLE_TYPES
        and a.opened_on < world.first_day
        and not a.closes_on
        and not a.concentrated_ticker
        and a.household_id != FEATURED_HOUSEHOLD
        and a.start_value >= 300_000
    ]
    # One pattern per household keeps each flag's story simple. The first, a structuring
    # pattern, is in a household of Advisor A's.
    by_household: dict[str, list] = {}
    for account in sorted(candidates, key=lambda a: a.account_number):
        by_household.setdefault(account.household_id, []).append(account)
    advisor_a = sorted(h for h in by_household if world.household(h).primary_advisor_id == ADVISOR_A)
    if not advisor_a:
        raise ValueError("no household of Advisor A's has an account that can carry a pattern")
    first = r.choice(advisor_a)
    households = [first, *r.sample(sorted(set(by_household) - {first}), sum(COUNTS.values()) - 1)]
    chosen = [r.choice(by_household[h]) for h in households]

    # Start days spread across the history, each pattern with its own stretch, ending early
    # enough that every flag arrives inside it.
    slots = len(chosen)
    span = (len(days) - 20) // slots
    starts = [days[10 + i * span + r.randint(0, span - 7)] for i in range(slots)]
    r.shuffle(starts)

    kinds = [STRUCTURING] * COUNTS[STRUCTURING] + [RAPID_MOVEMENT] * COUNTS[RAPID_MOVEMENT] + [DECOY] * COUNTS[DECOY]
    numbers = {kind: 0 for kind in COUNTS}
    patterns = []
    for kind, account, start in zip(kinds, chosen, starts, strict=True):
        numbers[kind] += 1
        key = f"{kind}-{numbers[kind]}"
        pr = rngs.rng(world.seed, "pattern", key)
        index = days.index(start)
        if kind == STRUCTURING:
            count = pr.choice([3, 4])
            offsets = sorted([0, *pr.sample(range(1, STRUCTURING_DAYS), count - 1)])
            flows = tuple(
                ScheduledFlow(
                    account.account_number, days[index + o], DEPOSIT,
                    Decimal(pr.randrange(9000, 9901, 100)), "MONEY_ORDER", key,
                )
                for o in offsets
            )  # fmt: skip
        elif kind == RAPID_MOVEMENT:
            wire_in = Decimal(pr.randrange(150_000, 400_001, 1_000))
            out = (wire_in * Decimal(str(round(pr.uniform(0.91, 0.99), 3)))).quantize(Decimal("1.00"))
            gap = pr.randint(1, RAPID_DAYS)
            flows = (
                ScheduledFlow(account.account_number, days[index], DEPOSIT, wire_in, "WIRE", key),
                ScheduledFlow(account.account_number, days[index + gap], WITHDRAWAL, out, "WIRE", key),
            )
        else:
            wire_in = Decimal(pr.randrange(150_000, 350_001, 1_000))
            flows = (ScheduledFlow(account.account_number, days[index], DEPOSIT, wire_in, "WIRE", key),)
        last = days.index(flows[-1].day)
        detected = days[last + 1] if kind != DECOY else None
        patterns.append(PlannedPattern(key, kind, account.account_number, account.household_id, flows, detected))

    reserved, frozen = [], []
    for p in patterns:
        first_index, last_index = days.index(p.flows[0].day), days.index(p.flows[-1].day)
        reserved.append(
            (p.account_number, days[max(0, first_index - RESERVE_MARGIN)], days[min(len(days) - 1, last_index + RESERVE_MARGIN)])
        )
        if p.pattern == RAPID_MOVEMENT:
            frozen.append((p.account_number, p.flows[0].day, p.flows[-1].day))
    schedule = Schedule(
        flows=tuple(sorted((f for p in patterns for f in p.flows), key=lambda f: (f.day, f.account_number))),
        reserved=tuple(reserved),
        frozen=tuple(frozen),
    )
    return PatternPlan(tuple(sorted(patterns, key=lambda p: p.key)), schedule)
