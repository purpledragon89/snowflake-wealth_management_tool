"""Step 7: the world. Same seed, same world; fake values in their safe ranges; counts near the spec."""

import csv
import re
from collections import Counter
from decimal import Decimal

import pytest

from wealth_pipeline.config import Settings
from wealth_pipeline.fees import FeeSchedule
from wealth_pipeline.world import build, load_world, portfolios
from wealth_pipeline.writers import mappings


@pytest.fixture(scope="module")
def settings():
    return Settings(_env_file=None)


@pytest.fixture(scope="module")
def world(settings):
    return load_world(settings)


def test_the_same_seed_gives_the_same_world(settings, world):
    assert load_world(settings) == world


def test_another_seed_gives_another_world(settings, world):
    other = load_world(settings.model_copy(update={"world_seed": settings.world_seed + 1}))
    assert [c.tax_id for c in other.clients] != [c.tax_id for c in world.clients]


def test_counts_are_near_the_spec(world):
    assert len(world.branches) == 2
    assert len(world.advisors) == 8
    assert Counter(a.branch_id for a in world.advisors) == {"BR-01": 4, "BR-02": 4}
    assert len(world.associates) == 3
    assert all(2 <= len(a.advisor_ids) <= 3 for a in world.associates)
    assert len(world.households) == 110
    assert 180 <= len(world.clients) <= 220
    assert 315 <= len(world.accounts) <= 385
    assert sum(1 for h in world.households if h.secondary_advisor_id) == 25


def test_every_account_holds_about_fifteen_securities(world):
    for account in world.accounts:
        assert len(account.stocks) == portfolios.STOCK_COUNT
        assert len(set(account.stocks)) == portfolios.STOCK_COUNT
        assert account.concentrated_ticker not in account.stocks


def test_restrictions_rule_out_their_tickers(world):
    for account in world.accounts:
        excluded = portfolios.excluded(world.household(account.household_id).restriction)
        assert not excluded & {*account.stocks, account.concentrated_ticker}


def test_fake_values_stay_in_their_safe_ranges(world):
    tax_id = re.compile(r"9\d{2}-(\d{2})-\d{4}")
    for client in world.clients:
        match = tax_id.fullmatch(client.tax_id)
        assert match and int(match.group(1)) < 50, client.client_id
        assert re.fullmatch(r"555-01\d{2}", client.phone_number), client.client_id
        assert re.fullmatch(r"\d{3}", client.phone_area_code)
        assert client.email.endswith("@example.com"), client.client_id
    assert len({c.tax_id for c in world.clients}) == len(world.clients)
    assert len({c.email for c in world.clients}) == len(world.clients)


def test_identifiers_follow_the_spec(world):
    assert all(re.fullmatch(r"HH-\d{5}", h.household_id) for h in world.households)
    assert all(re.fullmatch(r"CL-\d{6}", c.client_id) for c in world.clients)
    assert all(re.fullmatch(r"\d{4}-\d{4}-\d{2}", a.account_number) for a in world.accounts)
    assert all(re.fullmatch(r"ADV-\d{3}", a.advisor_id) for a in world.advisors)
    assert len({a.account_number for a in world.accounts}) == len(world.accounts)
    assert len({c.client_id for c in world.clients}) == len(world.clients)


def test_accounts_belong_to_their_households(world):
    for account in world.accounts:
        household = world.household(account.household_id)
        branch = world.branch(household.branch_id)
        assert account.office_code == branch.office_code
        assert account.model_portfolio == household.risk_profile
        if account.account_type in ("JOINT", "TRUST"):
            assert account.client_id is None
        else:
            assert world.client(account.client_id).household_id == account.household_id


def test_secondary_advisors_share_the_primarys_branch(world):
    for household in world.households:
        if household.secondary_advisor_id:
            assert household.secondary_advisor_id != household.primary_advisor_id
            assert world.advisor(household.secondary_advisor_id).branch_id == household.branch_id
        assert world.advisor(household.primary_advisor_id).branch_id == household.branch_id


def test_the_whitfield_household_matches_the_samples(world):
    dana = world.client("CL-000123")
    assert (dana.first_name, dana.last_name, dana.household_id) == ("Dana", "Whitfield", "HH-00045")
    assert dana.tax_id == "900-12-3456"
    household = world.household("HH-00045")
    assert (household.primary_advisor_id, household.secondary_advisor_id) == ("ADV-007", "ADV-005")
    assert household.fee_tier == "TIER_2"
    assert world.advisor("ADV-007").name == "Priya Raman"
    roth = world.account("8812-4471-09")
    assert (roth.account_type, roth.client_id, roth.concentrated_ticker) == ("ROTH_IRA", "CL-000123", "AAPL")
    assert world.account("8812-4471-12").account_type == "JOINT"
    statement = next(s for s in world.statements if s.household_id == "HH-00045")
    assert statement.target_allocation == {"us_equity": 50, "intl_equity": 15, "bonds": 30, "cash": 5}
    assert (statement.max_position_pct, statement.restriction) == (10, "no_tobacco")


def test_concentrated_positions_exceed_their_households_limit(world):
    concentrated = [a for a in world.accounts if a.concentrated_ticker]
    assert len(concentrated) == build.CONCENTRATED_HOUSEHOLDS
    for account in concentrated:
        household_assets = sum(a.start_value for a in world.accounts_of(account.household_id) if a.opened_on < world.first_day)
        share = account.start_value * account.concentrated_weight / household_assets
        limits = [s.max_position_pct for s in world.statements if s.household_id == account.household_id]
        limit = Decimal(limits[-1] if limits else build.FIRM_POSITION_LIMIT) / 100
        assert share > limit, account.account_number
        assert account.concentrated_weight <= Decimal("0.5")


def test_accounts_add_up_to_each_households_assets(world):
    assert all(a.start_value > 0 for a in world.accounts)
    whitfield = sum(a.start_value for a in world.accounts_of("HH-00045"))
    assert whitfield == Decimal("1200000.00")


def test_fee_tiers_come_from_the_schedule(settings, world):
    schedule = FeeSchedule.from_file(settings.fee_schedule_file)
    for household in world.households:
        assets = sum(a.start_value for a in world.accounts_of(household.household_id) if a.opened_on < world.first_day)
        assert household.fee_tier == schedule.tier_for(assets)


def test_policy_statements(world):
    households = {s.household_id for s in world.statements}
    assert len(households) == 25
    assert len(world.statements) == 27  # two households have a newer statement
    for statement in world.statements:
        assert sum(statement.target_allocation.values()) == 100
        assert statement.max_position_pct in (8, 10, 12, 15, 20)
    assert sum(1 for h in world.households if h.restriction) >= 5


def test_accounts_open_and_close_during_the_history(world):
    opening = [a for a in world.accounts if a.opened_on >= world.first_day]
    closing = [a for a in world.accounts if a.closes_on]
    assert len(opening) == build.NEW_ACCOUNTS
    assert len(closing) == build.CLOSING_ACCOUNTS
    assert not {a.account_number for a in opening} & {a.account_number for a in closing}


def test_every_demo_user_has_a_mapping(tmp_path, world):
    counts = mappings.write(world, tmp_path)
    folder = tmp_path / "mappings"
    with (folder / "user_map.csv").open(newline="") as file:
        users = {row["snowflake_user"]: row for row in csv.DictReader(file)}
    assert set(users) == {"DEMO_ADVISOR_A", "DEMO_ADVISOR_B", "DEMO_BRANCH_MANAGER", "DEMO_COMPLIANCE", "DEMO_AML_OFFICER"}
    assert users["DEMO_ADVISOR_A"]["advisor_id"] == "ADV-007"
    assert users["DEMO_BRANCH_MANAGER"]["branch_id"] == "BR-01"
    assert users["DEMO_COMPLIANCE"]["advisor_id"] == ""

    with (folder / "advisor_household.csv").open(newline="") as file:
        links = list(csv.DictReader(file))
    assert {"advisor_id": "ADV-007", "household_id": "HH-00045", "relationship": "primary"} in links
    assert {"advisor_id": "ADV-005", "household_id": "HH-00045", "relationship": "secondary"} in links
    assert counts == {"user_map.csv": 5, "advisor_household.csv": 135, "advisor_branch.csv": 8, "associate_advisor.csv": 7}
    for user in ("DEMO_ADVISOR_A", "DEMO_ADVISOR_B"):
        assert any(link["advisor_id"] == users[user]["advisor_id"] for link in links)


def test_mapping_files_are_byte_identical_on_a_rerun(tmp_path, world):
    mappings.write(world, tmp_path / "a")
    mappings.write(world, tmp_path / "b")
    for name in mappings.FILES:
        assert (tmp_path / "a" / "mappings" / name).read_bytes() == (tmp_path / "b" / "mappings" / name).read_bytes()


def test_the_world_needs_the_model_portfolio_etfs(settings):
    from wealth_pipeline import universe

    securities = [s for s in universe.read_universe(settings.universe_file) if s.ticker != "AGG"]
    days = [settings.history_start] * 126
    with pytest.raises(ValueError, match="AGG"):
        build.build_world(1, securities, days, FeeSchedule.from_file(settings.fee_schedule_file))
