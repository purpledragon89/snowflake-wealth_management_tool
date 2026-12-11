"""Builds the world from WORLD_SEED: the firm, its households, clients and accounts (build plan, step 7).

Targets from the spec's Scale table: 2 branches, 8 advisors, 3 associates, about 110 households,
200 clients and 350 accounts, each holding about 15 securities plus cash.

The Whitfield household, HH-00045, is fixed rather than drawn, so the samples in the README,
the spec and the design plan describe real rows: Dana Whitfield (CL-000123), her Roth IRA
8812-4471-09 with a concentrated AAPL position, and the joint account 8812-4471-12, with
Advisor A, ADV-007, as primary advisor and Advisor B, ADV-005, as secondary.

Every value a person could mistake for a real one comes from a range set aside for fiction
(spec, Conventions): tax IDs start with 9 with middle digits below 50, phone numbers are
555-0100 to 555-0199, and emails are at example.com.
"""

from __future__ import annotations

import re
from collections.abc import Sequence
from dataclasses import dataclass, replace
from datetime import date, timedelta
from decimal import Decimal
from random import Random

from wealth_pipeline import rng as rngs
from wealth_pipeline.fees import FeeSchedule
from wealth_pipeline.rng import cents
from wealth_pipeline.universe import Security
from wealth_pipeline.world import portfolios
from wealth_pipeline.world.model import (
    Account,
    Advisor,
    Associate,
    Beneficiary,
    Branch,
    Client,
    DemoUser,
    Household,
    PolicyStatement,
    World,
)

HOUSEHOLDS = 110
NEW_ACCOUNTS = 5
CLOSING_ACCOUNTS = 3
CONCENTRATED_HOUSEHOLDS = 6
SECONDARY_ADVISOR_HOUSEHOLDS = 25
POLICY_STATEMENTS = 25
NEWER_STATEMENTS = 2
FIRM_POSITION_LIMIT = 10  # percent, for households without a policy statement (spec, 9)
CUSTODIAN_ID = "CUST-A"

FEATURED_HOUSEHOLD = "HH-00045"
FEATURED_CLIENT = "CL-000123"
FEATURED_ROTH, FEATURED_JOINT = "8812-4471-09", "8812-4471-12"
# Dana Whitfield's risk assessment and the household's policy statement, a week before the history.
FEATURED_STATEMENT_ON = date(2026, 3, 2)
ADVISOR_A, ADVISOR_B = "ADV-007", "ADV-005"

BRANCHES = (
    Branch("BR-01", "Cherry Creek", "Denver", "CO", "8812"),
    Branch("BR-02", "Pearl Street", "Boulder", "CO", "5521"),
)
ADVISOR_BRANCHES = {
    "ADV-001": "BR-02", "ADV-002": "BR-02", "ADV-003": "BR-02", "ADV-004": "BR-02",
    "ADV-005": "BR-01", "ADV-006": "BR-01", "ADV-007": "BR-01", "ADV-008": "BR-01",
}  # fmt: skip
ASSOCIATES = (
    Associate("ASC-01", ("ADV-001", "ADV-002", "ADV-003")),
    Associate("ASC-02", ("ADV-005", "ADV-007")),
    Associate("ASC-03", ("ADV-006", "ADV-008")),
)
# Only two of the eight advisors have Snowflake users, both in BR-01 (spec, 8).
DEMO_USERS = (
    DemoUser("DEMO_ADVISOR_A", "advisor", advisor_id=ADVISOR_A),
    DemoUser("DEMO_ADVISOR_B", "advisor", advisor_id=ADVISOR_B),
    DemoUser("DEMO_BRANCH_MANAGER", "branch_manager", branch_id="BR-01"),
    DemoUser("DEMO_COMPLIANCE", "compliance"),
    DemoUser("DEMO_AML_OFFICER", "aml_officer"),
)

PROFILE_WEIGHTS = {"CONSERVATIVE": 15, "MODERATE": 25, "MODERATE_GROWTH": 30, "GROWTH": 20, "AGGRESSIVE": 10}
SCORE_RANGES = {
    "CONSERVATIVE": (10, 29),
    "MODERATE": (30, 49),
    "MODERATE_GROWTH": (50, 64),
    "GROWTH": (65, 79),
    "AGGRESSIVE": (80, 95),
}
AREA_CODES = ("303", "720", "970", "719")
# Relative account sizes within a household, before a random spread.
ACCOUNT_SIZE = {"TAXABLE": 1.0, "IRA": 0.8, "ROTH_IRA": 0.35, "JOINT": 1.2, "TRUST": 1.5}
# A concentrated position's share of its household's assets: above every policy statement's
# limit for these households, so each one raises an alert.
CONCENTRATED_SHARE = (0.16, 0.26)
CONCENTRATED_LIMITS = (8, 10, 12, 15)
POSITION_LIMITS = (8, 10, 10, 10, 12, 15, 20)
MAX_ACCOUNT_WEIGHT = 0.5  # a concentrated position's largest share of its own account


@dataclass(frozen=True)
class _Plan:
    """What's drawn for a household before its people and accounts."""

    profile: str
    aum: Decimal
    primary: str
    secondary: str | None
    concentrated: bool
    restriction: str | None


def _pick(r: Random, weights: dict[str, int]) -> str:
    keys = sorted(weights)
    return r.choices(keys, weights=[weights[k] for k in keys])[0]


def _date_between(r: Random, first: date, last: date) -> date:
    return first + timedelta(days=r.randint(0, (last - first).days))


def _slug(text: str) -> str:
    return re.sub(r"[^a-z]", "", text.lower())


def household_ids() -> list[str]:
    return [f"HH-{n:05d}" for n in range(1, HOUSEHOLDS + 1)]


class _Builder:
    def __init__(self, seed: int, securities: Sequence[Security], days: Sequence[date], fees: FeeSchedule) -> None:
        self.seed = seed
        self.days = list(days)
        self.first_day = self.days[0]
        self.fees = fees
        tickers = {s.ticker for s in securities}
        missing = [t for t in (*portfolios.ETFS, "AAPL") if t not in tickers]
        if missing:
            raise ValueError(f"the universe is missing {missing}, which the model portfolios and the samples need")
        self.equities = sorted(s.ticker for s in securities if s.security_type == "EQUITY")
        self.tax_ids: set[str] = {"900-12-3456"}
        self.emails: set[str] = {"dana.whitfield@example.com"}
        self.account_numbers: set[str] = {FEATURED_ROTH, FEATURED_JOINT}
        self.statement_set: set[str] = set()

    def r(self, *key: object) -> Random:
        return rngs.rng(self.seed, *key)

    # -- the plan for each household ------------------------------------------------------------

    def plans(self) -> dict[str, _Plan]:
        primaries = self.primary_advisors()
        secondaries = self.secondary_advisors(primaries)
        concentrated = self.concentrated_households()
        self.statement_set = self.statement_households(concentrated)
        plans = {}
        for household_id in household_ids():
            r = self.r("household", household_id)
            if household_id == FEATURED_HOUSEHOLD:
                profile, aum, restriction = "MODERATE_GROWTH", Decimal("1200000.00"), "no_tobacco"
            else:
                profile = _pick(r, PROFILE_WEIGHTS)
                aum = rngs.lognormal_money(r, 1_500_000, 0.8, 150_000, 20_000_000)
                restriction = None
                if household_id in self.statement_set and r.random() < 0.4:
                    restriction = r.choice(sorted(portfolios.RESTRICTIONS))
            plans[household_id] = _Plan(
                profile, aum, primaries[household_id], secondaries.get(household_id), household_id in concentrated, restriction
            )
        return plans

    def primary_advisors(self) -> dict[str, str]:
        """About 14 households per advisor, with the Whitfield household Advisor A's."""
        ids = sorted(ADVISOR_BRANCHES) * (HOUSEHOLDS // len(ADVISOR_BRANCHES) + 1)
        self.r("advisor-assignment").shuffle(ids)
        assigned = dict(zip(household_ids(), ids, strict=False))
        if assigned[FEATURED_HOUSEHOLD] != ADVISOR_A:
            swap = next(h for h in household_ids() if assigned[h] == ADVISOR_A)
            assigned[swap], assigned[FEATURED_HOUSEHOLD] = assigned[FEATURED_HOUSEHOLD], ADVISOR_A
        return assigned

    def secondary_advisors(self, primaries: dict[str, str]) -> dict[str, str]:
        """About 25 households have a second advisor from the primary's branch."""
        r = self.r("secondary-advisors")
        others = [h for h in household_ids() if h != FEATURED_HOUSEHOLD]
        secondary = {FEATURED_HOUSEHOLD: ADVISOR_B}
        for household_id in sorted(r.sample(others, SECONDARY_ADVISOR_HOUSEHOLDS - 1)):
            primary = primaries[household_id]
            colleagues = sorted(a for a, b in ADVISOR_BRANCHES.items() if b == ADVISOR_BRANCHES[primary] and a != primary)
            secondary[household_id] = r.choice(colleagues)
        return secondary

    def concentrated_households(self) -> set[str]:
        others = [h for h in household_ids() if h != FEATURED_HOUSEHOLD]
        return {FEATURED_HOUSEHOLD, *self.r("concentrated").sample(others, CONCENTRATED_HOUSEHOLDS - 1)}

    def statement_households(self, concentrated: set[str]) -> set[str]:
        """25 households with a policy statement: every concentrated one, and a sample of the rest."""
        others = sorted(set(household_ids()) - concentrated)
        return concentrated | set(self.r("policy-statements").sample(others, POLICY_STATEMENTS - len(concentrated)))

    # -- people -----------------------------------------------------------------------------------

    def advisors(self) -> tuple[Advisor, ...]:
        advisors = []
        for advisor_id, branch_id in sorted(ADVISOR_BRANCHES.items()):
            if advisor_id == ADVISOR_A:
                advisors.append(Advisor(advisor_id, "Priya", "Raman", branch_id, date(2014, 8, 18)))
                continue
            fake = rngs.faker(self.seed, "advisor", advisor_id)
            first, last = fake.first_name(), fake.last_name()
            hired = _date_between(self.r("advisor-hired", advisor_id), date(2003, 1, 6), date(2023, 6, 30))
            advisors.append(Advisor(advisor_id, first, last, branch_id, hired))
        return tuple(advisors)

    def tax_id(self, r: Random) -> str:
        while True:
            value = f"9{r.randint(0, 99):02d}-{r.randint(0, 49):02d}-{r.randint(1, 9999):04d}"
            if value not in self.tax_ids:
                self.tax_ids.add(value)
                return value

    def email(self, first: str, last: str) -> str:
        base = f"{_slug(first)}.{_slug(last)}"
        email, n = f"{base}@example.com", 2
        while email in self.emails:
            email, n = f"{base}{n}@example.com", n + 1
        self.emails.add(email)
        return email

    def client(self, household_id: str, index: int, first: str, last: str, profile: str) -> Client:
        """A drawn client. The ID is set once every household's clients are known."""
        r = self.r("client", household_id, index)
        score_low, score_high = SCORE_RANGES[profile]
        kyc = r.choices(["verified", "pending", "expired"], weights=[85, 8, 7])[0]
        return Client(
            client_id="",
            household_id=household_id,
            first_name=first,
            last_name=last,
            dob=self.first_day - timedelta(days=r.randint(30 * 365, 85 * 365)),
            tax_id=self.tax_id(r),
            email=self.email(first, last),
            phone_area_code=r.choice(AREA_CODES),
            phone_number=f"555-01{r.randint(0, 99):02d}",
            tax_filing_status="single",
            risk_score=r.randint(score_low, score_high),
            risk_profile=profile,
            risk_assessed_on=_date_between(r, date(2024, 3, 1), self.first_day - timedelta(days=7)),
            beneficiaries=self.beneficiaries(r, household_id, index, last),
            kyc_status=kyc,
            kyc_verified_on=None if kyc == "pending" else _date_between(r, date(2021, 1, 4), self.first_day - timedelta(days=7)),
        )

    def beneficiaries(self, r: Random, household_id: str, index: int, last: str) -> tuple[Beneficiary, ...]:
        count = r.choices([0, 1, 2, 3], weights=[15, 35, 35, 15])[0]
        if count == 0:
            return ()
        fake = rngs.faker(self.seed, "beneficiaries", household_id, index)
        shares = {1: [100], 2: [50, 50], 3: [34, 33, 33]}[count]
        relationships = ["spouse", "child", "child", "sibling"]
        return tuple(Beneficiary(f"{fake.first_name()} {last}", r.choice(relationships), pct) for pct in shares)

    def household_clients(self, household_id: str, profile: str) -> list[Client]:
        if household_id == FEATURED_HOUSEHOLD:
            return self.featured_clients()
        r = self.r("household-members", household_id)
        size = r.choices([1, 2, 3], weights=[35, 55, 10])[0]
        last = rngs.faker(self.seed, "household-name", household_id).last_name()
        members = []
        for i in range(size):
            fake = rngs.faker(self.seed, "client", household_id, i)
            first = fake.first_name()
            member_last = last if i == 0 or r.random() < 0.8 else fake.last_name()
            members.append(self.client(household_id, i, first, member_last, profile))
        return self.filing_statuses(members, r)

    @staticmethod
    def filing_statuses(members: list[Client], r: Random) -> list[Client]:
        if len(members) >= 2:
            couple = "married_joint" if r.random() < 0.85 else "married_separate"
            statuses = [couple, couple] + ["single"] * (len(members) - 2)
        else:
            statuses = [r.choices(["single", "head_of_household", "married_joint"], weights=[60, 25, 15])[0]]
        return [replace(m, tax_filing_status=s) for m, s in zip(members, statuses, strict=True)]

    def featured_clients(self) -> list[Client]:
        dana = Client(
            client_id=FEATURED_CLIENT,
            household_id=FEATURED_HOUSEHOLD,
            first_name="Dana",
            last_name="Whitfield",
            dob=date(1961, 4, 9),
            tax_id="900-12-3456",
            email="dana.whitfield@example.com",
            phone_area_code="212",
            phone_number="555-0142",
            tax_filing_status="married_joint",
            risk_score=62,
            risk_profile="MODERATE_GROWTH",
            risk_assessed_on=FEATURED_STATEMENT_ON,
            beneficiaries=(Beneficiary("Sam Whitfield", "child", 50), Beneficiary("Alex Whitfield", "child", 50)),
            kyc_status="verified",
            kyc_verified_on=date(2025, 11, 2),
        )
        jordan = replace(
            self.client(FEATURED_HOUSEHOLD, 1, "Jordan", "Whitfield", "MODERATE_GROWTH"),
            tax_filing_status="married_joint",
            kyc_status="verified",
            kyc_verified_on=date(2025, 11, 2),
        )
        return [dana, jordan]

    @staticmethod
    def numbered(clients: list[Client]) -> list[Client]:
        """Numbers clients in household order, then gives Dana Whitfield CL-000123 by a swap."""
        numbered = [replace(c, client_id=f"CL-{n:06d}") for n, c in enumerate(clients, start=1)]
        dana = next(i for i, c in enumerate(numbered) if c.household_id == FEATURED_HOUSEHOLD and c.first_name == "Dana")
        holder = next((i for i, c in enumerate(numbered) if c.client_id == FEATURED_CLIENT), None)
        if holder is not None and holder != dana:
            numbered[holder] = replace(numbered[holder], client_id=numbered[dana].client_id)
        numbered[dana] = replace(numbered[dana], client_id=FEATURED_CLIENT)
        return numbered

    # -- accounts ---------------------------------------------------------------------------------

    def account_number(self, r: Random, office_code: str) -> str:
        while True:
            number = f"{office_code}-{r.randint(1000, 9999)}-{r.randint(1, 99):02d}"
            if number not in self.account_numbers:
                self.account_numbers.add(number)
                return number

    def stocks(self, r: Random, restriction: str | None, avoid: set[str]) -> tuple[str, ...]:
        allowed = [t for t in self.equities if t not in portfolios.excluded(restriction) and t not in avoid]
        return tuple(sorted(r.sample(allowed, portfolios.STOCK_COUNT)))

    def household_accounts(self, household_id: str, members: list[Client], plan: _Plan, branch: Branch) -> list[Account]:
        if household_id == FEATURED_HOUSEHOLD:
            return self.featured_accounts(members, plan, branch)
        r = self.r("accounts", household_id)
        kinds: list[tuple[str, str | None]] = []
        for member in members:
            for kind in r.sample(["TAXABLE", "IRA", "ROTH_IRA"], k=r.choices([1, 2], weights=[45, 55])[0]):
                kinds.append((kind, member.client_id))
        if len(members) >= 2 and r.random() < 0.7:
            kinds.append(("JOINT", None))
        if r.random() < (0.35 if plan.aum > 3_000_000 else 0.05):
            kinds.append(("TRUST", None))

        sizes = [ACCOUNT_SIZE[kind] * r.uniform(0.6, 1.4) for kind, _ in kinds]
        concentrated_index, weight = None, 0.0
        if plan.concentrated:
            concentrated_index = max(range(len(kinds)), key=lambda i: sizes[i])
            sizes, weight = self.make_room(sizes, concentrated_index, r.uniform(*CONCENTRATED_SHARE))

        total = sum(sizes)
        values = [cents(plan.aum * Decimal(str(size / total))) for size in sizes]
        values[0] += plan.aum - sum(values)  # the rounding remainder, so the accounts add up to the household
        accounts = []
        for i, ((kind, client_id), value) in enumerate(zip(kinds, values, strict=True)):
            ticker = None
            if i == concentrated_index:
                ticker = r.choice([t for t in self.equities if t not in portfolios.excluded(plan.restriction)])
            accounts.append(
                Account(
                    account_number=self.account_number(r, branch.office_code),
                    custodian_id=CUSTODIAN_ID,
                    household_id=household_id,
                    client_id=client_id,
                    account_type=kind,
                    opened_on=_date_between(r, date(2008, 1, 2), date(2025, 12, 31)),
                    model_portfolio=plan.profile,
                    start_value=value,
                    stocks=self.stocks(r, plan.restriction, {ticker} if ticker else set()),
                    concentrated_ticker=ticker,
                    concentrated_weight=Decimal(str(round(weight, 4))) if ticker else None,
                )
            )
        return accounts

    @staticmethod
    def make_room(sizes: list[float], index: int, share: float) -> tuple[list[float], float]:
        """Sizes the concentrated account so the position is `share` of the household and at most half the account."""
        total = sum(sizes)
        weight = share * total / sizes[index]
        if weight <= MAX_ACCOUNT_WEIGHT or len(sizes) == 1:
            return sizes, min(weight, 1.0)
        target = share * total / MAX_ACCOUNT_WEIGHT
        scale = (total - target) / (total - sizes[index])
        resized = [target if i == index else size * scale for i, size in enumerate(sizes)]
        return resized, MAX_ACCOUNT_WEIGHT

    def featured_accounts(self, members: list[Client], plan: _Plan, branch: Branch) -> list[Account]:
        """The Whitfields' three accounts. AAPL is 40% of the Roth IRA, 15% of the household."""
        r = self.r("accounts", FEATURED_HOUSEHOLD)
        dana, jordan = members
        return [
            Account(
                FEATURED_ROTH, CUSTODIAN_ID, FEATURED_HOUSEHOLD, dana.client_id, "ROTH_IRA", date(2019, 6, 3),
                plan.profile, Decimal("450000.00"), self.stocks(r, plan.restriction, {"AAPL"}), "AAPL", Decimal("0.40"),
            ),
            Account(
                FEATURED_JOINT, CUSTODIAN_ID, FEATURED_HOUSEHOLD, None, "JOINT", date(2015, 2, 17),
                plan.profile, Decimal("430000.00"), self.stocks(r, plan.restriction, set()),
            ),
            Account(
                self.account_number(r, branch.office_code), CUSTODIAN_ID, FEATURED_HOUSEHOLD, jordan.client_id, "IRA",
                date(2012, 9, 24), plan.profile, Decimal("320000.00"), self.stocks(r, plan.restriction, set()),
            ),
        ]  # fmt: skip

    def account_changes(self, accounts: list[Account], clients: list[Client], households: dict[str, Household]) -> list[Account]:
        """Five accounts open during the history and three close (spec, 5)."""
        r = self.r("account-changes")
        candidates = sorted(c.client_id for c in clients if c.household_id != FEATURED_HOUSEHOLD)
        by_id = {c.client_id: c for c in clients}
        new_accounts = []
        for client_id in sorted(r.sample(candidates, NEW_ACCOUNTS)):
            household = households[by_id[client_id].household_id]
            held = {a.account_type for a in accounts if a.client_id == client_id}
            kind = next((k for k in ("ROTH_IRA", "TAXABLE", "IRA") if k not in held), "TAXABLE")
            office = next(b.office_code for b in BRANCHES if b.branch_id == household.branch_id)
            new_accounts.append(
                Account(
                    account_number=self.account_number(r, office),
                    custodian_id=CUSTODIAN_ID,
                    household_id=household.household_id,
                    client_id=client_id,
                    account_type=kind,
                    opened_on=r.choice(self.days[10:115]),
                    model_portfolio=household.risk_profile,
                    start_value=rngs.lognormal_money(r, 60_000, 0.7, 10_000, 400_000),
                    stocks=self.stocks(r, household.restriction, set()),
                )
            )
        closable = sorted(
            a.account_number
            for a in accounts
            if a.household_id != FEATURED_HOUSEHOLD and a.concentrated_ticker is None and a.client_id is not None
        )
        closes = {number: r.choice(self.days[20:110]) for number in sorted(r.sample(closable, CLOSING_ACCOUNTS))}
        kept = [replace(a, closes_on=closes[a.account_number]) if a.account_number in closes else a for a in accounts]
        return kept + new_accounts

    # -- investment policy statements -----------------------------------------------------------

    def policy_statements(self, plans: dict[str, _Plan]) -> list[PolicyStatement]:
        """25 statements, one per household, and a newer one for two of them (spec, 9)."""
        statements = []
        for household_id in sorted(self.statement_set):
            plan = plans[household_id]
            r = self.r("policy-statement", household_id)
            targets = dict(portfolios.ASSET_CLASS_TARGETS[plan.profile])
            if household_id == FEATURED_HOUSEHOLD:
                effective, limit = FEATURED_STATEMENT_ON, 10
            else:
                if r.random() < 0.3 and targets["bonds"] >= 10:
                    shift = r.choice([5, -5])
                    targets["us_equity"] += shift
                    targets["bonds"] -= shift
                effective = _date_between(r, date(2024, 1, 8), self.first_day - timedelta(days=3))
                limit = r.choice(CONCENTRATED_LIMITS if plan.concentrated else POSITION_LIMITS)
            statements.append(
                PolicyStatement(
                    household_id, effective, 1, portfolios.OBJECTIVES[plan.profile], plan.profile, targets, limit, plan.restriction
                )
            )

        # Two households sign a newer statement during the history, so the rule that only the
        # latest is indexed has something to prove.
        r = self.r("newer-statements")
        eligible = [s for s in statements if s.household_id != FEATURED_HOUSEHOLD and not plans[s.household_id].concentrated]
        newer = sorted(r.sample(eligible, NEWER_STATEMENTS), key=lambda s: s.household_id)
        for statement, day in zip(newer, (self.days[60], self.days[90]), strict=True):
            limit = 12 if statement.max_position_pct != 12 else 15
            statements.append(replace(statement, effective_date=day, max_position_pct=limit))
        return sorted(statements, key=lambda s: (s.household_id, s.effective_date))

    # -- the whole world --------------------------------------------------------------------------

    def build(self) -> World:
        plans = self.plans()
        members = {h: self.household_clients(h, plans[h].profile) for h in household_ids()}
        clients = self.numbered([c for h in household_ids() for c in members[h]])
        by_household: dict[str, list[Client]] = {}
        for client in clients:
            by_household.setdefault(client.household_id, []).append(client)

        households: dict[str, Household] = {}
        accounts: list[Account] = []
        for household_id in household_ids():
            plan = plans[household_id]
            branch = next(b for b in BRANCHES if b.branch_id == ADVISOR_BRANCHES[plan.primary])
            people = by_household[household_id]
            households[household_id] = Household(
                household_id=household_id,
                household_name=f"{people[0].last_name} Household",
                primary_advisor_id=plan.primary,
                secondary_advisor_id=plan.secondary,
                branch_id=branch.branch_id,
                risk_profile=plan.profile,
                fee_tier=self.fees.tier_for(plan.aum),
                restriction=plan.restriction,
            )
            accounts.extend(self.household_accounts(household_id, people, plan, branch))

        accounts = self.account_changes(accounts, clients, households)
        return World(
            seed=self.seed,
            first_day=self.first_day,
            branches=BRANCHES,
            advisors=self.advisors(),
            associates=ASSOCIATES,
            households=tuple(households[h] for h in household_ids()),
            clients=tuple(sorted(clients, key=lambda c: c.client_id)),
            accounts=tuple(sorted(accounts, key=lambda a: a.account_number)),
            statements=tuple(self.policy_statements(plans)),
            demo_users=DEMO_USERS,
        )


def build_world(seed: int, securities: Sequence[Security], days: Sequence[date], fees: FeeSchedule) -> World:
    """The world for WORLD_SEED. days are the history's trading days, which date the account changes."""
    if len(days) < 120:
        raise ValueError("the world needs the history's trading days, at least 120 of them")
    return _Builder(seed, securities, days, fees).build()
