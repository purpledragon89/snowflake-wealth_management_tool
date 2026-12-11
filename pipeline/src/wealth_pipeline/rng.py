"""Seeded random generators, so the same WORLD_SEED always generates the same data (design plan, Part C).

Each seed comes from a SHA-256 hash of the world seed and a key, such as the entity and date,
never from Python's hash(), which changes with every process. One generator per key means a
date's values don't depend on how many values earlier dates drew, so a replay to day D and a
replay to D−1 plus one more day draw exactly the same numbers.
"""

from __future__ import annotations

import hashlib
import random
from decimal import ROUND_HALF_UP, Decimal
from functools import lru_cache

from faker import Faker

CENT = Decimal("0.01")


def seed_for(world_seed: int, *key: object) -> int:
    """The first 8 bytes of sha256("<world_seed>|<key>|..."), as an integer."""
    text = "|".join([str(world_seed), *(str(part) for part in key)])
    return int.from_bytes(hashlib.sha256(text.encode("utf-8")).digest()[:8], "big")


def rng(world_seed: int, *key: object) -> random.Random:
    return random.Random(seed_for(world_seed, *key))


@lru_cache(maxsize=1)
def _faker() -> Faker:
    return Faker("en_US")


def faker(world_seed: int, *key: object) -> Faker:
    """A Faker seeded for one record. It's shared, so use it before asking for the next record's."""
    fake = _faker()
    fake.seed_instance(seed_for(world_seed, "faker", *key))
    return fake


def cents(value: Decimal | int | str) -> Decimal:
    """Money, rounded half up to the cent, so a replay can't drift by a cent."""
    return Decimal(value).quantize(CENT, rounding=ROUND_HALF_UP)


def money(r: random.Random, low: float, high: float) -> Decimal:
    """A random amount of money from low to high, to the cent."""
    return cents(Decimal(str(round(r.uniform(low, high), 2))))


def lognormal_money(r: random.Random, median: float, sigma: float, low: float, high: float) -> Decimal:
    """A right-skewed amount around median, clipped to low and high, to the cent."""
    import math

    value = min(max(r.lognormvariate(math.log(median), sigma), low), high)
    return cents(Decimal(str(round(value, 2))))
