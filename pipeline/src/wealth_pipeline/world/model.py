"""The firm and its clients, as generated once from WORLD_SEED (build plan, step 7).

These are the clean values. The writers add the planted problems when they write files
(planted.py), so the ledger and the tests always work on clean data.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal

RISK_PROFILES = ("CONSERVATIVE", "MODERATE", "MODERATE_GROWTH", "GROWTH", "AGGRESSIVE")
ACCOUNT_TYPES = ("TAXABLE", "IRA", "ROTH_IRA", "JOINT", "TRUST")
SHARED_ACCOUNT_TYPES = ("JOINT", "TRUST")  # a household's, with no single client


@dataclass(frozen=True)
class Branch:
    branch_id: str
    branch_name: str
    city: str
    state: str
    office_code: str  # the first part of every account number the branch opens


@dataclass(frozen=True)
class Advisor:
    advisor_id: str
    first_name: str
    last_name: str
    branch_id: str
    hire_date: date

    @property
    def name(self) -> str:
        return f"{self.first_name} {self.last_name}"


@dataclass(frozen=True)
class Associate:
    associate_id: str
    advisor_ids: tuple[str, ...]


@dataclass(frozen=True)
class Beneficiary:
    name: str
    relationship: str
    pct: int


@dataclass(frozen=True)
class Client:
    client_id: str
    household_id: str
    first_name: str
    last_name: str
    dob: date
    tax_id: str
    email: str
    phone_area_code: str
    phone_number: str
    tax_filing_status: str
    risk_score: int
    risk_profile: str
    risk_assessed_on: date
    beneficiaries: tuple[Beneficiary, ...]
    kyc_status: str
    kyc_verified_on: date | None

    @property
    def name(self) -> str:
        return f"{self.first_name} {self.last_name}"


@dataclass(frozen=True)
class Household:
    household_id: str
    household_name: str
    primary_advisor_id: str
    secondary_advisor_id: str | None
    branch_id: str
    risk_profile: str
    fee_tier: str
    restriction: str | None  # a key of portfolios.RESTRICTIONS, from its investment policy statement


@dataclass(frozen=True)
class Account:
    account_number: str
    custodian_id: str
    household_id: str
    client_id: str | None  # empty for a joint or trust account
    account_type: str
    opened_on: date
    model_portfolio: str
    start_value: Decimal  # the value on the first history date, or the first deposit for a new account
    stocks: tuple[str, ...]  # the individual stocks its model portfolio holds
    concentrated_ticker: str | None = None  # a position never rebalanced, which feeds the alerts
    concentrated_weight: Decimal | None = None
    closes_on: date | None = None  # sells everything that day, and withdraws the cash the next

    @property
    def office_code(self) -> str:
        return self.account_number[:4]

    @property
    def account_no(self) -> str:
        return self.account_number[5:]


@dataclass(frozen=True)
class PolicyStatement:
    """One investment policy statement: a household's targets, limit and restrictions (spec, 9)."""

    household_id: str
    effective_date: date
    version: int
    objective: str
    risk_profile: str
    target_allocation: dict[str, int]  # us_equity, intl_equity, bonds, cash, in percent
    max_position_pct: int
    restriction: str | None


@dataclass(frozen=True)
class DemoUser:
    snowflake_user: str
    person_type: str
    advisor_id: str | None = None
    associate_id: str | None = None
    branch_id: str | None = None


@dataclass(frozen=True)
class World:
    seed: int
    first_day: date
    branches: tuple[Branch, ...]
    advisors: tuple[Advisor, ...]
    associates: tuple[Associate, ...]
    households: tuple[Household, ...]
    clients: tuple[Client, ...]
    accounts: tuple[Account, ...]
    statements: tuple[PolicyStatement, ...]
    demo_users: tuple[DemoUser, ...]
    _index: dict = field(default_factory=dict, compare=False, repr=False)

    def __post_init__(self) -> None:
        self._index.update(
            household={h.household_id: h for h in self.households},
            client={c.client_id: c for c in self.clients},
            account={a.account_number: a for a in self.accounts},
            advisor={a.advisor_id: a for a in self.advisors},
            branch={b.branch_id: b for b in self.branches},
        )

    def household(self, household_id: str) -> Household:
        return self._index["household"][household_id]

    def client(self, client_id: str) -> Client:
        return self._index["client"][client_id]

    def account(self, account_number: str) -> Account:
        return self._index["account"][account_number]

    def advisor(self, advisor_id: str) -> Advisor:
        return self._index["advisor"][advisor_id]

    def branch(self, branch_id: str) -> Branch:
        return self._index["branch"][branch_id]

    def clients_of(self, household_id: str) -> list[Client]:
        return [c for c in self.clients if c.household_id == household_id]

    def accounts_of(self, household_id: str) -> list[Account]:
        return [a for a in self.accounts if a.household_id == household_id]
