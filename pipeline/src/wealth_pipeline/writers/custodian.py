"""The custodian's three daily files: accounts, positions and transactions (spec, 5 to 7).

Each value comes clean from the ledger or the world, and planted.py decides which ones are sent
wrong. The rows are sorted, so the same day always gives the same bytes.
"""

from __future__ import annotations

from collections.abc import Sequence
from datetime import UTC, date, datetime, time
from decimal import Decimal

from wealth_pipeline import planted
from wealth_pipeline import rng as rngs
from wealth_pipeline.sim.ledger import CASH, DayResult, PositionRow, Txn
from wealth_pipeline.world.model import Account, World

SOURCE = "custodian"
ACCOUNTS_HEADER = [
    "account_number", "custodian_id", "household_id", "client_id", "account_type", "opened_on", "model_portfolio", "status",
    "updated_at",
]  # fmt: skip
POSITIONS_HEADER = ["business_date", "account_number", "ticker", "quantity", "cost_basis_total", "market_value"]
TRANSACTIONS_HEADER = [
    "transaction_id", "business_date", "office_code", "account_no", "type", "ticker", "quantity", "price", "amount",
    "method", "trade_date", "trade_time",
]  # fmt: skip


def utc_text(moment: datetime) -> str:
    return moment.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


# ------------------------------------------------------------------------------------------
# Accounts
# ------------------------------------------------------------------------------------------


def account_rows(world: World, day: date, result: DayResult | None) -> list[list[str]]:
    """The first day: every open account. Later days: the accounts opened or closed that day."""
    rows = []
    if result is None:
        moment = datetime.combine(day, time(6, 0), tzinfo=UTC)
        for account in world.accounts:
            if account.opened_on <= day:
                rows.append(_account_row(world, day, account, "open", moment))
        return rows
    for number in result.opened:
        rows.append(_account_row(world, day, world.account(number), "open", _update_time(world, number, day)))
    for number in result.closed:
        rows.append(_account_row(world, day, world.account(number), "closed", _update_time(world, number, day)))
    return sorted(rows)


def _update_time(world: World, number: str, day: date) -> datetime:
    seconds = rngs.rng(world.seed, "account-update", number, day).randint(14 * 3600, 22 * 3600)
    return datetime.combine(day, time(seconds // 3600, seconds % 3600 // 60, seconds % 60), tzinfo=UTC)


def _account_row(world: World, day: date, account: Account, status: str, moment: datetime) -> list[str]:
    household_id = planted.household_id_variant(world.seed, account.account_number, day, account.household_id)
    return [
        account.account_number,
        account.custodian_id,
        household_id or account.household_id,
        account.client_id or "",
        account.account_type,
        account.opened_on.isoformat(),
        account.model_portfolio,
        status,
        utc_text(moment),
    ]


# ------------------------------------------------------------------------------------------
# Positions
# ------------------------------------------------------------------------------------------


def quantity_text(ticker: str, quantity: Decimal) -> str:
    return f"{quantity:.2f}" if ticker == CASH else str(int(quantity))


def position_rows(
    day: date,
    positions: Sequence[PositionRow],
    closed_positions: Sequence[tuple[str, str]] = (),
    wrong_cost_basis: tuple[str, str] | None = None,
) -> list[list[str]]:
    """Every open account's holdings, plus each position closed today as a zero row (planted).

    wrong_cost_basis names the (account, ticker) whose cost basis v1 of the restated date gets wrong.
    """
    rows = []
    for p in positions:
        cost = p.cost_basis
        if wrong_cost_basis == (p.account_number, p.ticker):
            cost = planted.wrong_cost_basis(cost)
        rows.append(
            (p.account_number, p.ticker, quantity_text(p.ticker, p.quantity), planted.money(cost, day), planted.money(p.market_value, day))
        )
    zero = planted.money(Decimal("0.00"), day)
    rows.extend((number, ticker, "0", zero, zero) for number, ticker in closed_positions)
    return [[day.isoformat(), *row] for row in sorted(rows)]


def zero_rows(rows: Sequence[Sequence[str]]) -> int:
    return sum(1 for row in rows if row[3] == "0")


# ------------------------------------------------------------------------------------------
# Transactions
# ------------------------------------------------------------------------------------------


def price_text(price: Decimal | None) -> str:
    """Up to four decimals, at least two: 181.40, 99.4375."""
    if price is None:
        return ""
    text = f"{price:.4f}".rstrip("0")
    whole, _, decimals = text.partition(".")
    return f"{whole}.{decimals.ljust(2, '0')}"


def transaction_rows(world: World, transactions: Sequence[Txn]) -> list[list[str]]:
    rows = []
    for t in transactions:
        account = world.account(t.account_number)
        amount = -t.amount if planted.amount_sign_flipped(world.seed, t.transaction_id, t.amount) else t.amount
        ticker = ""
        if t.ticker:
            ticker = planted.ticker_variant(world.seed, t.transaction_id, t.ticker) or t.ticker
        rows.append(
            [
                t.transaction_id,
                t.business_date.isoformat(),
                account.office_code,
                account.account_no,
                t.type,
                ticker,
                "" if t.quantity is None else str(t.quantity),
                price_text(t.price),
                f"{amount:.2f}",
                t.method or "",
                t.business_date.isoformat(),
                t.trade_time.strftime("%H:%M:%S"),
            ]
        )
    return sorted(rows)


def planted_counts(world: World, transactions: Sequence[Txn]) -> dict[str, int]:
    """How many transactions carry each planted problem, for the tests."""
    flipped = sum(1 for t in transactions if planted.amount_sign_flipped(world.seed, t.transaction_id, t.amount))
    variants = sum(
        1
        for t in transactions
        if t.ticker and planted.ticker_variant(world.seed, t.transaction_id, t.ticker) is not None
    )
    return {"wrong_sign": flipped, "ticker_variant": variants}
