"""Writes the four access mapping CSVs for SECURITYADMIN to load (design plan, Part B, Mappings).

They're plain CSV with a header row, the shape GOVERNANCE.ACCESS.MAPPINGS_CSV reads: an empty
field loads as NULL. They never go through the batch stage, bronze or Prefect's ingest service.
run_step2.sh --mappings uploads them to GOVERNANCE.ACCESS.MAPPINGS_STAGE and runs 09_mappings.sql.
"""

from __future__ import annotations

import csv
import io
from pathlib import Path

from wealth_pipeline.delivery import write_atomic
from wealth_pipeline.world.model import World

FOLDER = "mappings"
FILES = {
    "user_map.csv": ["snowflake_user", "person_type", "advisor_id", "associate_id", "branch_id"],
    "advisor_household.csv": ["advisor_id", "household_id", "relationship"],
    "advisor_branch.csv": ["advisor_id", "branch_id"],
    "associate_advisor.csv": ["associate_id", "advisor_id"],
}


def rows(world: World) -> dict[str, list[list[str]]]:
    """Each file's rows, sorted, so the same world always writes the same bytes."""
    user_map = [
        [u.snowflake_user, u.person_type, u.advisor_id or "", u.associate_id or "", u.branch_id or ""] for u in world.demo_users
    ]
    advisor_household = []
    for household in world.households:
        advisor_household.append([household.primary_advisor_id, household.household_id, "primary"])
        if household.secondary_advisor_id:
            advisor_household.append([household.secondary_advisor_id, household.household_id, "secondary"])
    advisor_branch = [[a.advisor_id, a.branch_id] for a in world.advisors]
    associate_advisor = [[s.associate_id, advisor_id] for s in world.associates for advisor_id in s.advisor_ids]
    return {
        "user_map.csv": sorted(user_map),
        "advisor_household.csv": sorted(advisor_household),
        "advisor_branch.csv": sorted(advisor_branch),
        "associate_advisor.csv": sorted(associate_advisor),
    }


def write(world: World, out_dir: Path) -> dict[str, int]:
    """Writes the four files to out_dir/mappings/. Returns each file's row count."""
    counts = {}
    for name, body in rows(world).items():
        buffer = io.StringIO()
        writer = csv.writer(buffer, lineterminator="\n")
        writer.writerow(FILES[name])
        writer.writerows(body)
        write_atomic(out_dir / FOLDER / name, buffer.getvalue().encode("utf-8"))
        counts[name] = len(body)
    return counts
