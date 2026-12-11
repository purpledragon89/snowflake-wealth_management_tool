"""The firm's tiered AUM fee schedule, read from dbt/seeds/fee_schedule.csv, the same file dbt seeds.

A household pays each tier's annual rate on the part of its assets inside that tier, a quarter of
it on the first business day of each quarter, on the assets at the previous close.
"""

from __future__ import annotations

import csv
from dataclasses import dataclass
from decimal import Decimal
from pathlib import Path

from wealth_pipeline.rng import cents

COLUMNS = ["tier", "aum_from", "aum_to", "annual_fee_rate"]


@dataclass(frozen=True)
class Tier:
    tier: str
    aum_from: Decimal
    aum_to: Decimal | None
    annual_fee_rate: Decimal


class FeeSchedule:
    def __init__(self, tiers: list[Tier]) -> None:
        tiers = sorted(tiers, key=lambda t: t.aum_from)
        if not tiers or tiers[0].aum_from != 0:
            raise ValueError("the fee schedule's first tier must start at 0")
        for lower, upper in zip(tiers, tiers[1:]):
            if lower.aum_to != upper.aum_from:
                raise ValueError(f"{lower.tier} must end where {upper.tier} starts")
        if tiers[-1].aum_to is not None:
            raise ValueError("the fee schedule's top tier must have no upper bound")
        self.tiers = tiers

    @classmethod
    def from_file(cls, path: Path) -> FeeSchedule:
        with path.open(newline="", encoding="utf-8") as file:
            reader = csv.DictReader(file)
            if reader.fieldnames != COLUMNS:
                raise ValueError(f"{path.name}: expected the columns {COLUMNS}, found {reader.fieldnames}")
            return cls(
                [
                    Tier(
                        row["tier"],
                        Decimal(row["aum_from"]),
                        Decimal(row["aum_to"]) if row["aum_to"] else None,
                        Decimal(row["annual_fee_rate"]),
                    )
                    for row in reader
                ]
            )

    def tier_for(self, aum: Decimal) -> str:
        """The tier a household's assets reach, which the CRM records as its fee tier."""
        for tier in reversed(self.tiers):
            if aum >= tier.aum_from:
                return tier.tier
        return self.tiers[0].tier

    def annual_fee(self, aum: Decimal) -> Decimal:
        fee = Decimal(0)
        for tier in self.tiers:
            top = aum if tier.aum_to is None else min(aum, tier.aum_to)
            if top > tier.aum_from:
                fee += (top - tier.aum_from) * tier.annual_fee_rate
        return fee

    def quarterly_fee(self, aum: Decimal) -> Decimal:
        return cents(self.annual_fee(aum) / 4)
