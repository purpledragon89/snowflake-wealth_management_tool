"""The ledger: replays every business date from the starting holdings (build plan, step 8).

The state on any date is a replay from the first history date, never a stored value. Its only
inputs are the world, the recorded closes (PRICES_DAILY), the dividends as each day's actions
file showed them, and the planted patterns' schedule. None of them changes once recorded, so a
replay to day D always gives the same state, and equals a replay to D-1 plus one more day.

Each account, each day, in this order:

1. An account opening today gets its first deposit, invested the next trading day. An account
   that sold everything yesterday withdraws its cash and closes.
2. Interest accrues on the previous close's cash, and is paid on the month's last trading day.
3. Dividends and fund capital gains are paid on the tenth trading day after the ex-dividend
   date, to accounts holding the security at the end of the trading day before it (Decision 3).
   A capital gain is paid as a DIVIDEND transaction, the custodian file's nearest type.
4. The quarterly fee, on the quarter's first trading day: a quarter of the household's annual
   fee on its assets at the previous close, shared across its accounts by value.
5. Deposits and withdrawals: the patterns' scheduled ones, and a few random ones. A withdrawal
   sells holdings first if the cash is short.
6. An account closing today sells everything.
7. Trading: cash deposited on an earlier day is invested in the most underweight holdings, or,
   if any holding has drifted more than 5 points from its target, the account is rebalanced.
   A concentrated position is never traded, and an account a pattern reserves doesn't trade.

Every trade executes at the day's close, at the session's close time. Money is Decimal, rounded
half up to the cent, and cash never goes below zero.
"""

from __future__ import annotations

from collections.abc import Sequence
from functools import lru_cache
from dataclasses import dataclass, field, replace
from datetime import date, time
from decimal import ROUND_CEILING, ROUND_FLOOR, Decimal
from typing import TYPE_CHECKING, Any

from wealth_pipeline import rng as rngs
from wealth_pipeline.fees import FeeSchedule
from wealth_pipeline.rng import cents
from wealth_pipeline.trading_calendar import NEW_YORK, TradingCalendar
from wealth_pipeline.world import portfolios
from wealth_pipeline.world.model import Account, World

if TYPE_CHECKING:
    from snowflake.connector import SnowflakeConnection

CASH = portfolios.CASH
ZERO = Decimal("0.00")
INTEREST_RATE = Decimal("0.0100")  # a year, on cash
DRIFT_LIMIT = Decimal("0.05")
MIN_TRADE = Decimal("500")
MIN_TRADE_SHARE = Decimal("0.001")  # of the account, so a large account doesn't trade crumbs
DIVIDEND_PAY_LAG = 10  # trading days after the ex-dividend date (Decision 3)
SNAPSHOTS_KEPT = DIVIDEND_PAY_LAG + 2
DEPOSIT_CHANCE = 0.022  # an account's chance of a random deposit on a given day
WITHDRAWAL_CHANCE = 0.012
IRA_TYPES = ("IRA", "ROTH_IRA")
IRA_DEPOSIT_MAX = 8_000
LARGE_WIRE = Decimal("100000")
INCOME_TIME, FEE_TIME = time(7, 0), time(6, 30)

DEPOSIT, WITHDRAWAL, BUY, SELL = "DEPOSIT", "WITHDRAWAL", "BUY", "SELL"
DIVIDEND, INTEREST, FEE = "DIVIDEND", "INTEREST", "FEE"
INCOME_ACTIONS = ("DIVIDEND", "CAPITAL_GAIN")


class MissingClose(Exception):
    """PRICES_DAILY has no close for a ticker on a date the replay needs."""


class SplitInWindow(Exception):
    """A held ticker split during the history. Corporate actions aren't processed (Decision 8)."""


class InsufficientCash(Exception):
    """An account can't raise the cash a withdrawal or fee needs. A schedule asked for too much."""


# ------------------------------------------------------------------------------------------
# Inputs
# ------------------------------------------------------------------------------------------


@dataclass(frozen=True)
class Action:
    """A dividend, split or fund capital gain, as one day's actions file showed it."""

    ticker: str
    action_date: date
    action_type: str
    value: Decimal
    seen_on: date


@dataclass
class Market:
    """Recorded closes by date and ticker, and every action as each day's file showed it."""

    closes: dict[date, dict[str, Decimal]] = field(default_factory=dict)
    actions: list[Action] = field(default_factory=list)

    def close(self, day: date, ticker: str) -> Decimal:
        try:
            return self.closes[day][ticker]
        except KeyError:
            raise MissingClose(f"PRICES_DAILY has no close for {ticker} on {day}") from None

    def add(self, other: Market) -> None:
        for day, closes in other.closes.items():
            self.closes.setdefault(day, {}).update(closes)
        known = set(self.actions)
        self.actions.extend(a for a in other.actions if a not in known)


def read_market(conn: SnowflakeConnection, first_day: date, last_day: date) -> Market:
    """Closes from PRICES_DAILY, and actions from LOADED files, for business dates in the range."""
    from wealth_pipeline.snowflake_io import query

    market = Market()
    closes_sql = "SELECT ticker, business_date, close FROM WEALTH.SILVER.PRICES_DAILY WHERE business_date BETWEEN %s AND %s"
    for row in query(conn, closes_sql, (first_day, last_day)):
        market.closes.setdefault(row["business_date"], {})[row["ticker"]] = Decimal(row["close"])
    actions_sql = (
        "SELECT a.ticker, a.action_date, a.action_type, a.value, a._business_date AS seen_on "
        "FROM WEALTH.SILVER.STG_YAHOO__ACTIONS AS a "
        "JOIN WEALTH.BRONZE.LOAD_AUDIT AS l ON l.file_name = a._file_name AND l.status = 'LOADED' "
        "WHERE a._business_date BETWEEN %s AND %s"
    )
    market.actions = sorted(
        {
            Action(row["ticker"], row["action_date"], row["action_type"], Decimal(row["value"]), row["seen_on"])
            for row in query(conn, actions_sql, (first_day, last_day))
        },
        key=lambda a: (a.seen_on, a.ticker, a.action_type, a.action_date),
    )
    return market


@dataclass(frozen=True)
class ScheduledFlow:
    """A deposit or withdrawal a planted pattern needs, on a fixed date (sim/patterns.py)."""

    account_number: str
    day: date
    type: str  # DEPOSIT or WITHDRAWAL
    amount: Decimal  # positive; the ledger signs it
    method: str
    pattern: str | None = None


@dataclass(frozen=True)
class Schedule:
    """The patterns' flows, and the dates each pattern account is reserved: no random flows,
    and when frozen, no trades either."""

    flows: tuple[ScheduledFlow, ...] = ()
    reserved: tuple[tuple[str, date, date], ...] = ()
    frozen: tuple[tuple[str, date, date], ...] = ()

    def flows_on(self, account_number: str, day: date) -> list[ScheduledFlow]:
        return [f for f in self.flows if f.account_number == account_number and f.day == day]

    def is_reserved(self, account_number: str, day: date) -> bool:
        return any(n == account_number and first <= day <= last for n, first, last in (*self.reserved, *self.frozen))

    def is_frozen(self, account_number: str, day: date) -> bool:
        return any(n == account_number and first <= day <= last for n, first, last in self.frozen)


# ------------------------------------------------------------------------------------------
# State and output
# ------------------------------------------------------------------------------------------


@dataclass
class Holding:
    quantity: int
    cost_basis: Decimal


@dataclass
class AccountState:
    status: str = "pending"  # pending (opens later), open, closing (sold out, withdraws next), closed
    cash: Decimal = ZERO
    holdings: dict[str, Holding] = field(default_factory=dict)
    invest_after: date | None = None  # cash deposited on this date waits to be invested
    accrued_interest: Decimal = Decimal(0)


@dataclass
class LedgerState:
    day: date
    accounts: dict[str, AccountState]
    # Each recent day's end-of-day quantities, for dividend entitlement.
    snapshots: dict[date, dict[str, dict[str, int]]] = field(default_factory=dict)


@dataclass(frozen=True)
class Txn:
    """One transaction as the ledger recorded it: clean values, signed from the account's view."""

    transaction_id: str
    business_date: date
    account_number: str
    type: str
    amount: Decimal
    ticker: str | None = None
    quantity: int | None = None
    price: Decimal | None = None
    method: str | None = None
    trade_time: time = time(0, 0)
    reason: str = ""  # what caused it, for the notes' recent events
    pattern: str | None = None  # the planted pattern it belongs to, for the flags writer


@dataclass(frozen=True)
class DayResult:
    day: date
    transactions: tuple[Txn, ...]
    closed_positions: tuple[tuple[str, str], ...]  # (account, ticker) sold to zero today
    opened: tuple[str, ...]
    closed: tuple[str, ...]


@dataclass(frozen=True)
class PositionRow:
    account_number: str
    ticker: str
    quantity: Decimal  # whole shares, or dollars for CASH
    cost_basis: Decimal
    market_value: Decimal


def transaction_id(day: date, sequence: int) -> str:
    return f"TR-{day:%Y%m%d}-{sequence:06d}"


# ------------------------------------------------------------------------------------------
# The ledger
# ------------------------------------------------------------------------------------------


class Ledger:
    def __init__(
        self,
        world: World,
        market: Market,
        calendar: TradingCalendar,
        fees: FeeSchedule,
        schedule: Schedule | None = None,
    ) -> None:
        self.world = world
        self.market = market
        self.calendar = calendar
        self.fees = fees
        self.schedule = schedule or Schedule()
        self.first_day = world.first_day

    # -- the first day ---------------------------------------------------------------------------

    def start(self) -> LedgerState:
        """The holdings at the first history date's close. That day has no transactions."""
        day = self.first_day
        accounts = {}
        for account in self.world.accounts:
            state = AccountState()
            if account.opened_on <= day:
                state.status = "open"
                self._starting_holdings(account, state, day)
            accounts[account.account_number] = state
        ledger = LedgerState(day, accounts)
        ledger.snapshots[day] = self._snapshot(ledger)
        return ledger

    def _starting_holdings(self, account: Account, state: AccountState, day: date) -> None:
        r = rngs.rng(self.world.seed, "starting-holdings", account.account_number)
        spent = ZERO
        managed = account.start_value
        if account.concentrated_ticker:
            value = account.start_value * account.concentrated_weight
            managed -= value
            spent += self._hold(state, account.concentrated_ticker, value, day, r.uniform(0.25, 0.6))
        for ticker, weight in portfolios.targets(account.model_portfolio, account.stocks).items():
            if ticker != CASH:
                spent += self._hold(state, ticker, managed * weight, day, r.uniform(0.55, 1.05))
        state.cash = account.start_value - spent

    def _hold(self, state: AccountState, ticker: str, value: Decimal, day: date, cost_ratio: float) -> Decimal:
        price = self.market.close(day, ticker)
        quantity = int((value / price).to_integral_value(rounding=ROUND_FLOOR))
        if quantity <= 0:
            return ZERO
        market_value = cents(quantity * price)
        state.holdings[ticker] = Holding(quantity, cents(market_value * Decimal(str(round(cost_ratio, 4)))))
        return market_value

    # -- one day ---------------------------------------------------------------------------------

    def step(self, state: LedgerState, day: date) -> DayResult:
        """Applies one trading day to the state, in place, and returns what happened."""
        expected = self.calendar.next_trading_day(state.day)
        if day != expected:
            raise ValueError(f"the replay is at {state.day}, so the next day is {expected}, not {day}")
        self._check_splits(day)
        previous = state.day
        fees = self._quarterly_fees(state, day, previous)
        income = self._income_due(day)
        day_ = _Day(self, state, day)

        for account in self.world.accounts:
            number = account.account_number
            account_state = state.accounts[number]
            day_.begin(account, account_state)
            if account_state.status == "pending":
                if account.opened_on <= day:
                    day_.open_account()
                continue
            if account_state.status == "closed":
                continue
            if account_state.status == "closing":
                day_.close_account()
                continue

            day_.accrue_interest(previous)
            day_.pay_income(income, state.snapshots)
            if self._is_month_end(day):
                day_.pay_interest()
            if number in fees:
                day_.charge_fee(fees[number])
            day_.external_flows()
            if account.closes_on == day:
                day_.sell_everything()
                continue
            if not self.schedule.is_frozen(number, day):
                day_.trade()

        state.day = day
        state.snapshots[day] = self._snapshot(state)
        for old in sorted(state.snapshots)[:-SNAPSHOTS_KEPT]:
            del state.snapshots[old]
        return day_.result()

    def replay(self, through: date, state: LedgerState | None = None) -> tuple[LedgerState, list[DayResult]]:
        """Replays from the state (the first day's, by default) through the date."""
        state = state or self.start()
        results = []
        while state.day < through:
            results.append(self.step(state, self.calendar.next_trading_day(state.day)))
        if state.day != through:
            raise ValueError(f"{through} isn't a trading day after {self.first_day}")
        return state, results

    def positions(self, state: LedgerState) -> list[PositionRow]:
        """Every open account's holdings at the state's close, CASH included, sorted."""
        rows = []
        closes = self.market.closes.get(state.day, {})
        for number, account_state in sorted(state.accounts.items()):
            if account_state.status not in ("open", "closing"):
                continue
            for ticker, holding in account_state.holdings.items():
                if ticker not in closes:
                    raise MissingClose(f"PRICES_DAILY has no close for {ticker} on {state.day}")
                rows.append(
                    PositionRow(
                        number, ticker, Decimal(holding.quantity), holding.cost_basis, cents(holding.quantity * closes[ticker])
                    )
                )
            rows.append(PositionRow(number, CASH, account_state.cash, account_state.cash, account_state.cash))
        return sorted(rows, key=lambda p: (p.account_number, p.ticker))

    # -- helpers ---------------------------------------------------------------------------------

    def _snapshot(self, state: LedgerState) -> dict[str, dict[str, int]]:
        return {
            number: {t: h.quantity for t, h in s.holdings.items() if h.quantity > 0}
            for number, s in state.accounts.items()
            if s.status in ("open", "closing")
        }

    def _check_splits(self, day: date) -> None:
        for action in self.market.actions:
            if action.action_type == "SPLIT" and action.seen_on <= day and action.action_date > self.first_day:
                raise SplitInWindow(
                    f"{action.ticker} split on {action.action_date}. Corporate actions aren't processed, so the "
                    "replay stops (Decision 8): drop the ticker from the universe, or apply the split's ratio."
                )

    def _income_due(self, day: date) -> list[Action]:
        """Dividends and capital gains paid today: ex-dividend ten trading days ago, as last seen by today."""
        ex_date = self.calendar.add_trading_days(day, -DIVIDEND_PAY_LAG)
        latest: dict[tuple[str, str, date], Action] = {}
        for action in self.market.actions:
            if action.action_type not in INCOME_ACTIONS or action.seen_on > day:
                continue
            if self._ex_trading_day(action.action_date) != ex_date:
                continue
            key = (action.ticker, action.action_type, action.action_date)
            if key not in latest or action.seen_on > latest[key].seen_on:
                latest[key] = action
        return [latest[key] for key in sorted(latest)]

    def _ex_trading_day(self, day: date) -> date:
        return _ex_trading_day(self.calendar, day)

    def _is_month_end(self, day: date) -> bool:
        return self.calendar.next_trading_day(day).month != day.month

    def _is_quarter_start(self, day: date, previous: date) -> bool:
        return day.month in (1, 4, 7, 10) and previous.month != day.month

    def _quarterly_fees(self, state: LedgerState, day: date, previous: date) -> dict[str, Decimal]:
        """Each account's share of its household's fee, if today starts a quarter."""
        if not self._is_quarter_start(day, previous):
            return {}
        values: dict[str, dict[str, Decimal]] = {}
        for account in self.world.accounts:
            account_state = state.accounts[account.account_number]
            if account_state.status != "open" or account.closes_on == day:
                continue
            value = account_state.cash + sum(
                (cents(h.quantity * self.market.close(previous, t)) for t, h in account_state.holdings.items()), start=ZERO
            )
            values.setdefault(account.household_id, {})[account.account_number] = value
        shares = {}
        for accounts in values.values():
            assets = sum(accounts.values(), start=ZERO)
            if assets <= 0:
                continue
            fee = self.fees.quarterly_fee(assets)
            split = {number: cents(fee * value / assets) for number, value in accounts.items()}
            largest = max(sorted(accounts), key=lambda n: accounts[n])
            split[largest] += fee - sum(split.values(), start=ZERO)
            shares.update({number: amount for number, amount in split.items() if amount > 0})
        return shares


@lru_cache(maxsize=4096)
def _ex_trading_day(calendar: TradingCalendar, day: date) -> date:
    """The ex-dividend date as a trading day. Yahoo dates actions on trading days; this is a guard."""
    return day if calendar.is_trading_day(day) else calendar.next_trading_day(day)


class _Day:
    """One day's work across every account, and what it recorded."""

    def __init__(self, ledger: Ledger, state: LedgerState, day: date) -> None:
        self.ledger = ledger
        self.state = state
        self.day = day
        self.closes = ledger.market.closes.get(day, {})
        self.close_time = ledger.calendar.close_time(day).astimezone(NEW_YORK).time()
        self.txns: list[Txn] = []
        self.closed_positions: list[tuple[str, str]] = []
        self.opened: list[str] = []
        self.closed: list[str] = []
        self.account: Account
        self.s: AccountState
        self.deposited_today = False
        self.flow_count = 0

    def begin(self, account: Account, account_state: AccountState) -> None:
        self.account, self.s = account, account_state
        self.deposited_today = False
        self.flow_count = 0

    def result(self) -> DayResult:
        numbered = tuple(replace(t, transaction_id=transaction_id(self.day, i)) for i, t in enumerate(self.txns, start=1))
        return DayResult(self.day, numbered, tuple(self.closed_positions), tuple(self.opened), tuple(self.closed))

    # -- recording ---------------------------------------------------------------------------------

    def record(self, type_: str, amount: Decimal, *, when: time, reason: str, **fields: Any) -> None:
        if self.s.cash < 0:
            raise InsufficientCash(f"{self.account.account_number} would go below zero cash on {self.day}")
        self.txns.append(
            Txn("", self.day, self.account.account_number, type_, amount, trade_time=when, reason=reason, **fields)
        )

    def price(self, ticker: str) -> Decimal:
        price = self.closes.get(ticker)
        if price is None:
            raise MissingClose(f"PRICES_DAILY has no close for {ticker} on {self.day}")
        return price

    def flow_time(self) -> time:
        self.flow_count += 1
        r = rngs.rng(self.ledger.world.seed, "flow-time", self.account.account_number, self.day, self.flow_count)
        seconds = r.randint(8 * 3600, 17 * 3600)
        return time(seconds // 3600, seconds % 3600 // 60, seconds % 60)

    # -- cash in and out -------------------------------------------------------------------------

    def deposit(self, amount: Decimal, method: str, reason: str, pattern: str | None = None) -> None:
        self.s.cash += amount
        self.deposited_today = True
        self.record(DEPOSIT, amount, when=self.flow_time(), reason=reason, method=method, pattern=pattern)

    def withdraw(self, amount: Decimal, method: str, reason: str, pattern: str | None = None) -> None:
        self.raise_cash(amount)
        self.s.cash -= amount
        self.record(WITHDRAWAL, -amount, when=self.flow_time(), reason=reason, method=method, pattern=pattern)

    def open_account(self) -> None:
        self.s.status = "open"
        self.opened.append(self.account.account_number)
        amount = self.account.start_value
        self.deposit(amount, "WIRE" if amount >= LARGE_WIRE else "ACH", "open")
        self.s.invest_after = self.day

    def close_account(self) -> None:
        if self.s.cash > 0:
            self.withdraw(self.s.cash, "WIRE" if self.s.cash >= LARGE_WIRE else "ACH", "close")
        self.s.status = "closed"
        self.closed.append(self.account.account_number)

    def accrue_interest(self, previous: date) -> None:
        days = (self.day - previous).days
        self.s.accrued_interest += self.s.cash * INTEREST_RATE * days / 365

    def pay_interest(self) -> None:
        amount = cents(self.s.accrued_interest)
        if amount > 0:
            self.s.cash += amount
            self.s.accrued_interest -= amount
            self.record(INTEREST, amount, when=INCOME_TIME, reason="interest")

    def pay_income(self, income: Sequence[Action], snapshots: dict[date, dict[str, dict[str, int]]]) -> None:
        for action in income:
            held = self.entitled_quantity(action, snapshots)
            amount = cents(held * action.value)
            if amount > 0:
                self.s.cash += amount
                self.record(DIVIDEND, amount, when=INCOME_TIME, reason=action.action_type.lower(), ticker=action.ticker)

    def entitled_quantity(self, action: Action, snapshots: dict[date, dict[str, dict[str, int]]]) -> int:
        """The quantity held at the end of the trading day before the ex-dividend date."""
        ledger = self.ledger
        ex_date = ledger._ex_trading_day(action.action_date)
        record_day = max(ledger.calendar.previous_trading_day(ex_date), ledger.first_day)
        snapshot = snapshots.get(record_day)
        if snapshot is None:
            raise ValueError(f"no holdings snapshot for {record_day}, which {action.ticker}'s dividend needs")
        return snapshot.get(self.account.account_number, {}).get(action.ticker, 0)

    def charge_fee(self, amount: Decimal) -> None:
        self.raise_cash(amount)
        self.s.cash -= amount
        self.record(FEE, -amount, when=FEE_TIME, reason="fee")

    def external_flows(self) -> None:
        number = self.account.account_number
        schedule = self.ledger.schedule
        for flow in schedule.flows_on(number, self.day):
            if flow.type == DEPOSIT:
                self.deposit(flow.amount, flow.method, "pattern", flow.pattern)
            else:
                self.withdraw(flow.amount, flow.method, "pattern", flow.pattern)
        if schedule.is_reserved(number, self.day) or self.account.closes_on == self.day:
            return
        r = rngs.rng(self.ledger.world.seed, "flows", number, self.day)
        draw = r.random()
        if draw < DEPOSIT_CHANCE:
            amount = rngs.lognormal_money(r, 5_000, 1.0, 200, 100_000)
            if self.account.account_type in IRA_TYPES:
                amount = min(amount, Decimal(IRA_DEPOSIT_MAX))
            self.deposit(amount, deposit_method(r, amount), "deposit")
        elif draw < DEPOSIT_CHANCE + WITHDRAWAL_CHANCE:
            cap = cents(self.account_value() / 10)
            amount = min(rngs.lognormal_money(r, 4_000, 0.9, 100, 60_000), cap)
            if amount >= Decimal("1.00"):
                self.withdraw(amount, withdrawal_method(r, amount), "withdrawal")

    # -- trading ---------------------------------------------------------------------------------

    def buy(self, ticker: str, quantity: int, reason: str) -> Decimal:
        price = self.price(ticker)
        cost = cents(quantity * price)
        if cost > self.s.cash:
            raise InsufficientCash(f"{self.account.account_number} can't pay for {quantity} {ticker} on {self.day}")
        holding = self.s.holdings.setdefault(ticker, Holding(0, ZERO))
        holding.quantity += quantity
        holding.cost_basis += cost
        self.s.cash -= cost
        self.record(BUY, -cost, when=self.close_time, reason=reason, ticker=ticker, quantity=quantity, price=price)
        return cost

    def sell(self, ticker: str, quantity: int, reason: str) -> Decimal:
        holding = self.s.holdings[ticker]
        quantity = min(quantity, holding.quantity)
        price = self.price(ticker)
        proceeds = cents(quantity * price)
        if quantity == holding.quantity:
            del self.s.holdings[ticker]
            self.closed_positions.append((self.account.account_number, ticker))
        else:
            holding.cost_basis -= cents(holding.cost_basis * quantity / holding.quantity)
            holding.quantity -= quantity
        self.s.cash += proceeds
        self.record(SELL, proceeds, when=self.close_time, reason=reason, ticker=ticker, quantity=quantity, price=price)
        return proceeds

    def sell_everything(self) -> None:
        for ticker in sorted(self.s.holdings):
            self.sell(ticker, self.s.holdings[ticker].quantity, "close")
        self.s.status = "closing"

    def market_values(self) -> dict[str, Decimal]:
        return {t: h.quantity * self.price(t) for t, h in self.s.holdings.items()}

    def account_value(self) -> Decimal:
        return self.s.cash + sum(self.market_values().values(), start=ZERO)

    def targets(self) -> dict[str, Decimal]:
        return portfolios.targets(self.account.model_portfolio, self.account.stocks)

    def managed_value(self, values: dict[str, Decimal]) -> Decimal:
        """The account's value outside its concentrated position, which the model portfolio governs."""
        return self.s.cash + sum((v for t, v in values.items() if t != self.account.concentrated_ticker), start=ZERO)

    def min_trade(self) -> Decimal:
        return max(MIN_TRADE, self.account_value() * MIN_TRADE_SHARE)

    def raise_cash(self, needed: Decimal) -> None:
        """Sells the most overweight holdings first until the cash covers needed."""
        if self.s.cash >= needed:
            return
        if self.ledger.schedule.is_frozen(self.account.account_number, self.day):
            raise InsufficientCash(f"{self.account.account_number} is reserved by a pattern and can't sell on {self.day}")
        values = self.market_values()
        managed = self.managed_value(values)
        targets = self.targets()
        order = sorted(
            (t for t in self.s.holdings if t != self.account.concentrated_ticker),
            key=lambda t: (-(values[t] - targets.get(t, ZERO) * managed), t),
        )
        for ticker in order:
            short = needed - self.s.cash
            if short <= 0:
                break
            quantity = int((short / self.price(ticker)).to_integral_value(rounding=ROUND_CEILING))
            self.sell(ticker, quantity, "raise_cash")
        if self.s.cash < needed:
            raise InsufficientCash(f"{self.account.account_number} can't raise {needed} on {self.day}")

    def trade(self) -> None:
        if self.s.invest_after is not None and self.s.invest_after < self.day:
            self.invest("invest")
            self.s.invest_after = self.day if self.deposited_today else None
            return
        if self.deposited_today:
            self.s.invest_after = self.day
            return
        if self.drift() > DRIFT_LIMIT:
            self.rebalance()

    def drift(self) -> Decimal:
        values = self.market_values()
        managed = self.managed_value(values)
        if managed <= 0:
            return ZERO
        targets = self.targets()
        weights = {t: values.get(t, ZERO) / managed for t in targets if t != CASH}
        weights[CASH] = self.s.cash / managed
        return max(abs(weights[t] - target) for t, target in targets.items())

    def invest(self, reason: str) -> None:
        """Buys the most underweight holdings with the cash above the cash target."""
        values = self.market_values()
        managed = self.managed_value(values)
        targets = self.targets()
        available = self.s.cash - targets[CASH] * managed
        minimum = self.min_trade()
        shortfalls = sorted(
            ((targets[t] * managed - values.get(t, ZERO), t) for t in targets if t != CASH),
            key=lambda pair: (-pair[0], pair[1]),
        )
        for shortfall, ticker in shortfalls:
            if available < minimum:
                break
            spend = min(shortfall, available)
            quantity = int((spend / self.price(ticker)).to_integral_value(rounding=ROUND_FLOOR))
            if quantity <= 0 or quantity * self.price(ticker) < minimum:
                continue
            available -= self.buy(ticker, quantity, reason)

    def rebalance(self) -> None:
        """Sells what's over its target, then buys what's under it."""
        values = self.market_values()
        managed = self.managed_value(values)
        targets = self.targets()
        minimum = self.min_trade()
        for ticker in sorted(t for t in targets if t != CASH and t in self.s.holdings):
            excess = values[ticker] - targets[ticker] * managed
            quantity = int((excess / self.price(ticker)).to_integral_value(rounding=ROUND_FLOOR))
            if quantity > 0 and quantity * self.price(ticker) >= minimum:
                self.sell(ticker, quantity, "rebalance")
        self.invest("rebalance")


def deposit_method(r: Any, amount: Decimal) -> str:
    """Never a money order of $3,000 or more, nor a wire of $150,000, so no random deposit looks like a pattern."""
    if amount >= 10_000:
        return r.choices(["ACH", "WIRE", "CHECK"], weights=[50, 35, 15])[0]
    method = r.choices(["ACH", "CHECK", "MONEY_ORDER"], weights=[70, 25, 5])[0]
    return "ACH" if method == "MONEY_ORDER" and amount >= 3_000 else method


def withdrawal_method(r: Any, amount: Decimal) -> str:
    method = r.choices(["ACH", "WIRE", "CHECK"], weights=[75, 15, 10])[0]
    return "ACH" if method == "WIRE" and amount < 5_000 else method
