"""Investment policy statements as PDFs, one or two pages each (spec, 9; build plan, step 13).

25 households have a statement, and two of them a newer one, 27 files in all. Each section has
its own numbered heading, so AI_PARSE_DOCUMENT in layout mode keeps them and silver can split a
statement into one passage per section. The allocation table writes its percentages in three
forms (planted.py). The metadata is fixed, so a rerun gives byte-identical files.

Files are named ips_<household_id>_<effective_date>_v<n>.pdf, under ips/ on LANDING.DOCS_STAGE.
"""

from __future__ import annotations

from datetime import UTC, date, datetime
from pathlib import Path

from fpdf import FPDF

from wealth_pipeline import planted
from wealth_pipeline.delivery import write_atomic
from wealth_pipeline.world.build import FEATURED_STATEMENT_ON
from wealth_pipeline.world.model import PolicyStatement, World

FOLDER = "ips"
FIXED_TIME = datetime(2026, 1, 1, tzinfo=UTC)
ROWS = (("us_equity", "US equity"), ("intl_equity", "International equity"), ("bonds", "Bonds"), ("cash", "Cash"))
PROFILE_TEXT = {
    "CONSERVATIVE": ("Conservative", "The clients accept little fluctuation in value and put preserving capital first."),
    "MODERATE": ("Moderate", "The clients accept modest fluctuation in value in exchange for some growth."),
    "MODERATE_GROWTH": ("Moderate growth", "The clients accept moderate fluctuation in value in pursuit of long-term growth."),
    "GROWTH": ("Growth", "The clients accept substantial fluctuation in value in pursuit of long-term growth."),
    "AGGRESSIVE": ("Aggressive", "The clients accept large swings in value, including losses over several years."),
}
# The Whitfield statement's forms, as the design plan's sample shows them.
FIXED_FORMS = {"HH-00045": {"us_equity": "percent", "intl_equity": "fraction", "bonds": "words", "cash": "percent"}}


def file_name(statement: PolicyStatement) -> str:
    return f"ips_{statement.household_id}_{statement.effective_date.isoformat()}_v{statement.version}.pdf"


def _long_date(day: date) -> str:
    return f"{day:%B} {day.day}, {day.year}"


def _latin1(text: str) -> str:
    """The core PDF fonts cover Latin-1 only. Faker's en_US names stay inside it; this is a guard."""
    return text.encode("latin-1", errors="replace").decode("latin-1")


def allocation_forms(seed: int, statement: PolicyStatement) -> dict[str, str]:
    fixed = FIXED_FORMS.get(statement.household_id)
    if fixed and statement.effective_date == FEATURED_STATEMENT_ON:
        return fixed
    return {key: planted.percent_form(seed, statement.household_id, statement.effective_date, key) for key, _ in ROWS}


def render(world: World, statement: PolicyStatement) -> bytes:
    household = world.household(statement.household_id)
    clients = sorted(world.clients_of(household.household_id), key=lambda c: (c.last_name, c.first_name))
    advisor = world.advisor(household.primary_advisor_id)
    forms = allocation_forms(world.seed, statement)

    pdf = FPDF(format="Letter")
    pdf.set_creation_date(FIXED_TIME)
    pdf.set_title(f"Investment Policy Statement, {household.household_name}")
    pdf.set_author("Wealth management demo (synthetic)")
    pdf.set_creator("wealth_pipeline")
    pdf.set_producer("wealth_pipeline")
    pdf.set_margins(22, 20, 22)
    pdf.set_auto_page_break(auto=True, margin=20)
    pdf.add_page()

    def heading(text: str, size: int = 13) -> None:
        pdf.ln(3)
        pdf.set_font("Helvetica", "B", size)
        pdf.multi_cell(0, 8, _latin1(text), new_x="LMARGIN", new_y="NEXT")

    def paragraph(text: str) -> None:
        pdf.set_font("Helvetica", "", 10.5)
        pdf.multi_cell(0, 5.5, _latin1(text), new_x="LMARGIN", new_y="NEXT")
        pdf.ln(1)

    pdf.set_font("Helvetica", "B", 18)
    pdf.cell(0, 12, "Investment Policy Statement", new_x="LMARGIN", new_y="NEXT")
    pdf.set_font("Helvetica", "", 10.5)
    pdf.cell(0, 6, _latin1(f"{household.household_name} ({household.household_id})"), new_x="LMARGIN", new_y="NEXT")
    pdf.cell(0, 6, f"Effective date: {_long_date(statement.effective_date)}", new_x="LMARGIN", new_y="NEXT")
    pdf.cell(0, 6, _latin1(f"Clients: {', '.join(c.name for c in clients)}"), new_x="LMARGIN", new_y="NEXT")
    pdf.cell(0, 6, _latin1(f"Advisor: {advisor.name}"), new_x="LMARGIN", new_y="NEXT")

    heading("1. Objective")
    paragraph(
        f"{statement.objective}. This statement sets out how the household's accounts are invested and the limits "
        "the advisor works within. It replaces any earlier statement from its effective date."
    )

    label, description = PROFILE_TEXT[statement.risk_profile]
    heading("2. Risk profile")
    paragraph(f"{label}. {description}")

    heading("3. Target allocation")
    pdf.set_font("Helvetica", "B", 10.5)
    pdf.cell(80, 7, "Asset class", border=1)
    pdf.cell(50, 7, "Target", border=1, new_x="LMARGIN", new_y="NEXT")
    pdf.set_font("Helvetica", "", 10.5)
    for key, name in ROWS:
        pdf.cell(80, 7, name, border=1)
        pdf.cell(50, 7, planted.percent_text(statement.target_allocation[key], forms[key]), border=1, new_x="LMARGIN", new_y="NEXT")
    pdf.ln(2)
    paragraph(
        "The accounts are rebalanced when any holding drifts more than five percentage points from its target. "
        "International equity and bonds are held through diversified funds."
    )

    heading("4. Concentration limit")
    paragraph(f"No single security may exceed {statement.max_position_pct}% of household assets.")

    heading("5. Restrictions")
    paragraph(planted_restriction(statement))

    heading("6. Signatures")
    pdf.set_font("Helvetica", "", 10.5)
    for person in [*(c.name for c in clients), f"{advisor.name}, Advisor"]:
        pdf.ln(6)
        pdf.cell(110, 6, "_" * 45)
        pdf.cell(0, 6, "Date: ____________", new_x="LMARGIN", new_y="NEXT")
        pdf.cell(0, 6, _latin1(person), new_x="LMARGIN", new_y="NEXT")
    return bytes(pdf.output())


def planted_restriction(statement: PolicyStatement) -> str:
    from wealth_pipeline.world import portfolios

    if not statement.restriction:
        return "None."
    return portfolios.RESTRICTIONS[statement.restriction][0]


def write(world: World, out_dir: Path) -> list[Path]:
    """Writes every statement to out_dir/ips/. Returns the paths, sorted."""
    paths = []
    for statement in world.statements:
        path = out_dir / FOLDER / file_name(statement)
        write_atomic(path, render(world, statement))
        paths.append(path)
    return sorted(paths)
