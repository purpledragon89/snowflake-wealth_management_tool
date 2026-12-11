"""Step 13: the investment policy statements. 27 PDFs, byte-identical on a rerun, with each
section's heading and the planted percentage forms."""

import re
import zlib

import pytest

from wealth_pipeline.config import Settings
from wealth_pipeline.world import load_world
from wealth_pipeline.writers import ips_pdf


@pytest.fixture(scope="module")
def world():
    return load_world(Settings(_env_file=None))


def pdf_text(data: bytes) -> str:
    """The text drawn on the page, from fpdf2's compressed content streams."""
    text = []
    for stream in re.findall(rb"stream\r?\n(.*?)\r?\nendstream", data, re.S):
        try:
            content = zlib.decompress(stream).decode("latin-1")
        except zlib.error:
            continue
        text += re.findall(r"\((.*?)\) ?Tj", content)
    return "\n".join(t.replace("\\(", "(").replace("\\)", ")") for t in text)


def test_every_statement_is_written_once(world, tmp_path):
    paths = ips_pdf.write(world, tmp_path)
    assert len(paths) == 27
    assert len({p.name for p in paths}) == 27
    assert all(re.fullmatch(r"ips_HH-\d{5}_\d{4}-\d{2}-\d{2}_v1\.pdf", p.name) for p in paths)
    households = [p.name[4:12] for p in paths]
    assert len(set(households)) == 25


def test_a_rerun_gives_byte_identical_files(world, tmp_path):
    first = ips_pdf.write(world, tmp_path / "a")
    second = ips_pdf.write(world, tmp_path / "b")
    assert [p.read_bytes() for p in first] == [p.read_bytes() for p in second]


def test_the_whitfield_statement_matches_the_sample(world):
    statement = next(s for s in world.statements if s.household_id == "HH-00045")
    text = pdf_text(ips_pdf.render(world, statement))
    for line in (
        "Investment Policy Statement",
        "Whitfield Household (HH-00045)",
        "Effective date: March 2, 2026",
        "Clients: Dana Whitfield, Jordan Whitfield",
        "Advisor: Priya Raman",
        "1. Objective",
        "3. Target allocation",
        "50%",
        "0.15",
        "thirty percent",
        "No single security may exceed 10% of household assets.",
        "No tobacco companies.",
        "6. Signatures",
    ):
        assert line in text, line


def test_each_section_has_its_heading(world):
    for statement in world.statements[:5]:
        text = pdf_text(ips_pdf.render(world, statement))
        for heading in ("1. Objective", "2. Risk profile", "3. Target allocation", "4. Concentration limit", "5. Restrictions", "6. Signatures"):
            assert heading in text


def test_percentages_come_in_three_forms(world):
    forms = set()
    for statement in world.statements:
        forms |= set(ips_pdf.allocation_forms(world.seed, statement).values())
    assert forms == {"percent", "fraction", "words"}


def test_the_newer_statements_change_the_limit(world):
    by_household = {}
    for statement in world.statements:
        by_household.setdefault(statement.household_id, []).append(statement)
    pairs = [s for s in by_household.values() if len(s) == 2]
    assert len(pairs) == 2
    for older, newer in pairs:
        assert newer.effective_date > older.effective_date
        assert newer.max_position_pct != older.max_position_pct
