"""The model portfolio seed, which gold's ALLOCATION reads, matches the generator's targets."""

import csv

from wealth_pipeline.config import Settings
from wealth_pipeline.world.portfolios import ASSET_CLASS_TARGETS

ASSET_CLASS = {"us_equity": "US_EQUITY", "intl_equity": "INTL_EQUITY", "bonds": "BOND", "cash": "CASH"}


def read_seed() -> dict[str, dict[str, int]]:
    path = Settings(_env_file=None).dbt_dir / "seeds" / "model_portfolios.csv"
    with path.open(newline="", encoding="utf-8") as file:
        reader = csv.DictReader(file)
        assert reader.fieldnames == ["risk_profile", "asset_class", "target_pct"]
        seed: dict[str, dict[str, int]] = {}
        for row in reader:
            seed.setdefault(row["risk_profile"], {})[row["asset_class"]] = int(row["target_pct"])
    return seed


def test_the_seed_matches_the_generators_targets():
    expected = {
        profile: {ASSET_CLASS[key]: pct for key, pct in targets.items()}
        for profile, targets in ASSET_CLASS_TARGETS.items()
    }
    assert read_seed() == expected


def test_each_profile_adds_up_to_100():
    assert all(sum(targets.values()) == 100 for targets in read_seed().values())
