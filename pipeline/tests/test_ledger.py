"""Step 8: the ledger replay, on made-up prices.

Reconciliation, cash never below zero, a replay to D equals a replay to D-1 plus one day, and
dividend entitlement by the ex-dividend date.
"""

import copy
import time
from collections import Counter, defaultdict
from decimal import Decimal

import pytest
from synthetic import DIVIDENDS, synthetic_market

from wealth_pipeline import universe
from wealth_pipeline.config import Settings
from wealth_pipeline.fees import FeeSchedule
from wealth_pipeline.sim.ledger import (
    CASH,
    Action,
    InsufficientCash,
    Ledger,
    MissingClose,
    Schedule,
    ScheduledFlow,
    SplitInWindow,
)
from wealth_pipeline.world import load_world


@pytest.fixture(scope="module")
def settings():
    return Settings(_env_file=None)


@pytest.fixture(scope="module")
def days(settings, calendar):
    return calendar.window(settings.history_start, settings.history_trading_days)


@pytest.fixture(scope="module")
def world(settings, calendar):
    return load_world(settings, calendar)


@pytest.fixture(scope="module")
def market(settings, calendar, days):
    return synthetic_market(calendar, days, universe.tickers(settings.universe_file))


@pytest.fixture(scope="module")
def fees(settings):
    return FeeSchedule.from_file(settings.fee_schedule_file)


@pytest.fixture(scope="module")
def replay(world, market, calendar, fees, days):
    """Every day's positions and results, from one replay through the whole history."""
    ledger = Ledger(world, market, calendar, fees)
    state = ledger.start()
    positions = {days[0]: ledger.positions(state)}
    results = {}
    for day in days[1:]:
        results[day] = ledger.step(state, day)
        positions[day] = ledger.positions(state)
    return ledger, positions, results


def quantities(rows):
    return {(p.account_number, p.ticker): p.quantity for p in rows}


def test_each_days_positions_equal_the_day_before_plus_its_transactions(replay, days):
    _, positions, results = replay
    for previous, day in zip(days, days[1:]):
        expected = defaultdict(Decimal, quantities(positions[previous]))
        for txn in results[day].transactions:
            expected[(txn.account_number, CASH)] += txn.amount
            if txn.type == "BUY":
                expected[(txn.account_number, txn.ticker)] += txn.quantity
            elif txn.type == "SELL":
                expected[(txn.account_number, txn.ticker)] -= txn.quantity
        actual = quantities(positions[day])
        closed = set(results[day].closed)
        for key, quantity in expected.items():
            if key[0] in closed:
                assert quantity == 0, (day, key)
            else:
                assert actual.get(key, Decimal(0)) == quantity, (day, key)
        assert set(actual) <= set(expected), day


def test_cash_never_goes_below_zero(replay):
    _, positions, _ = replay
    for rows in positions.values():
        assert all(p.quantity >= 0 for p in rows if p.ticker == CASH)
        assert all(p.quantity > 0 for p in rows if p.ticker != CASH)


def test_market_value_is_quantity_times_the_close(replay, market):
    _, positions, _ = replay
    day = max(positions)
    for row in positions[day]:
        if row.ticker != CASH:
            assert row.market_value == (row.quantity * market.closes[day][row.ticker]).quantize(Decimal("0.01"))


def test_a_replay_to_d_equals_a_replay_to_d_minus_1_plus_one_day(world, market, calendar, fees, days):
    ledger = Ledger(world, market, calendar, fees)
    target = days[45]
    straight, straight_results = ledger.replay(target)
    before, _ = ledger.replay(days[44])
    resumed = copy.deepcopy(before)
    last = ledger.step(resumed, target)
    assert resumed == straight
    assert last == straight_results[-1]
    again, again_results = ledger.replay(target)
    assert again == straight and again_results == straight_results


def test_transactions_are_numbered_and_signed(replay):
    _, _, results = replay
    for day, result in results.items():
        ids = [t.transaction_id for t in result.transactions]
        assert ids == [f"TR-{day:%Y%m%d}-{n:06d}" for n in range(1, len(ids) + 1)]
        for txn in result.transactions:
            if txn.type in ("BUY", "WITHDRAWAL", "FEE"):
                assert txn.amount < 0, txn
            else:
                assert txn.amount > 0, txn
            if txn.type in ("BUY", "SELL"):
                assert txn.quantity > 0 and txn.amount == (txn.quantity * txn.price).quantize(Decimal("0.01")).copy_sign(txn.amount)
            if txn.type in ("DEPOSIT", "WITHDRAWAL"):
                assert txn.method in ("ACH", "WIRE", "CHECK", "MONEY_ORDER")
            else:
                assert txn.method is None


def test_dividends_follow_the_ex_dividend_date(replay, world, calendar, days):
    ledger, positions, results = replay
    for ticker, index, amount in DIVIDENDS:
        ex_date = days[index]
        pay_date = calendar.add_trading_days(ex_date, 10)
        held = {p.account_number: p.quantity for p in positions[days[index - 1]] if p.ticker == ticker}
        paid = {t.account_number: t.amount for t in results[pay_date].transactions if t.type == "DIVIDEND" and t.ticker == ticker}
        expected = {n: (q * Decimal(amount)).quantize(Decimal("0.01")) for n, q in held.items()}
        # An account that closed before the pay date isn't paid: it has nowhere to put the cash.
        open_on_pay_date = {n for n in expected if not world.account(n).closes_on or world.account(n).closes_on >= pay_date}
        expected = {n: a for n, a in expected.items() if a > 0 and n in open_on_pay_date}
        assert paid == expected, ticker
        assert paid, ticker
        # Nothing else pays that dividend, on any other day.
        others = [t for d, r in results.items() if d != pay_date for t in r.transactions if t.type == "DIVIDEND" and t.ticker == ticker]
        assert all(t.business_date != pay_date for t in others)


def test_buying_on_the_ex_dividend_date_earns_no_dividend(world, market, calendar, fees, days):
    # A new account invests the day after it opens. Make that day a stock's ex-dividend date.
    ledger = Ledger(world, market, calendar, fees)
    opening = min((a for a in world.accounts if a.opened_on > days[0]), key=lambda a: a.opened_on)
    invest_day = calendar.next_trading_day(opening.opened_on)
    _, results = ledger.replay(invest_day)
    bought = {t.ticker for t in results[-1].transactions if t.account_number == opening.account_number and t.type == "BUY"}
    ticker = sorted(bought - {"AGG", "SPY"})[0]
    pay_date = calendar.add_trading_days(invest_day, 10)
    test_market = copy.deepcopy(market)
    test_market.actions.append(Action(ticker, invest_day, "DIVIDEND", Decimal("1.00"), invest_day))
    _, results = Ledger(world, test_market, calendar, fees).replay(pay_date)
    payees = {t.account_number for t in results[-1].transactions if t.type == "DIVIDEND" and t.ticker == ticker}
    assert opening.account_number not in payees
    holders = {a.account_number for a in world.accounts if ticker in a.stocks and a.opened_on <= days[0]}
    assert payees and payees <= holders


def test_a_late_dividend_is_still_paid(replay, calendar, days):
    _, _, results = replay
    ex_date = days[30]  # JNJ's, first seen three trading days late
    pay_date = calendar.add_trading_days(ex_date, 10)
    assert any(t.type == "DIVIDEND" and t.ticker == "JNJ" for t in results[pay_date].transactions)


def test_fees_are_charged_on_the_quarters_first_trading_day(replay, world, fees, days):
    ledger, positions, results = replay
    quarter_start = next(d for d in days[1:] if d.month == 4)
    previous = days[days.index(quarter_start) - 1]
    charged = Counter()
    for txn in results[quarter_start].transactions:
        if txn.type == "FEE":
            charged[world.account(txn.account_number).household_id] -= txn.amount
    assets = Counter()
    for row in positions[previous]:
        assets[world.account(row.account_number).household_id] += row.market_value
    assert set(charged) == set(assets)
    for household_id, fee in charged.items():
        assert fee == fees.quarterly_fee(assets[household_id]), household_id
    other_fees = [t for d, r in results.items() if d != quarter_start and d.month != 7 for t in r.transactions if t.type == "FEE"]
    assert not other_fees


def test_interest_is_paid_on_the_months_last_trading_day(replay, calendar):
    _, _, results = replay
    for day, result in results.items():
        paid = [t for t in result.transactions if t.type == "INTEREST"]
        is_month_end = calendar.next_trading_day(day).month != day.month
        assert bool(paid) == is_month_end, day


def test_accounts_open_and_close(replay, world, days):
    _, positions, results = replay
    for account in world.accounts:
        number = account.account_number
        if account.opened_on > days[0]:
            assert number not in {p.account_number for p in positions[days[0]]}
            assert number in results[account.opened_on].opened
            deposit = [t for t in results[account.opened_on].transactions if t.account_number == number]
            assert [t.type for t in deposit] == ["DEPOSIT"] and deposit[0].amount == account.start_value
        if account.closes_on:
            sells = [t for t in results[account.closes_on].transactions if t.account_number == number and t.reason == "close"]
            assert sells and all(t.type == "SELL" for t in sells)
            closed_on = days[days.index(account.closes_on) + 1]
            assert number in results[closed_on].closed
            assert number not in {p.account_number for p in positions[closed_on]}
            assert {(number, t.ticker) for t in sells} <= set(results[account.closes_on].closed_positions)


def test_concentrated_positions_are_never_traded(replay, world):
    _, _, results = replay
    concentrated = {(a.account_number, a.concentrated_ticker) for a in world.accounts if a.concentrated_ticker}
    for result in results.values():
        for txn in result.transactions:
            if txn.type in ("BUY", "SELL"):
                assert (txn.account_number, txn.ticker) not in concentrated


def test_volumes_are_near_the_spec(replay):
    _, positions, results = replay
    counts = Counter(t.type for r in results.values() for t in r.transactions)
    rows_per_day = sum(len(rows) for rows in positions.values()) / len(positions)
    assert 5_000 <= rows_per_day <= 6_500
    assert 1_200 <= counts["DEPOSIT"] + counts["WITHDRAWAL"] <= 1_900
    assert 3_000 <= counts["BUY"] + counts["SELL"] <= 7_500
    assert counts["FEE"] > 300  # two quarter starts, one fee per account each


def test_a_full_replay_takes_seconds(world, market, calendar, fees, days):
    started = time.perf_counter()
    Ledger(world, market, calendar, fees).replay(days[-1])
    assert time.perf_counter() - started < 20


def test_scheduled_flows_and_frozen_accounts(world, market, calendar, fees, days):
    account = next(a for a in world.accounts if a.account_type == "TAXABLE" and not a.concentrated_ticker and not a.closes_on)
    wire_in, wire_out = days[50], days[52]
    schedule = Schedule(
        flows=(
            ScheduledFlow(account.account_number, wire_in, "DEPOSIT", Decimal("180000.00"), "WIRE", "RAPID_MOVEMENT-1"),
            ScheduledFlow(account.account_number, wire_out, "WITHDRAWAL", Decimal("171000.00"), "WIRE", "RAPID_MOVEMENT-1"),
        ),
        frozen=((account.account_number, wire_in, wire_out),),
    )
    _, results = Ledger(world, market, calendar, fees, schedule).replay(days[55])
    mine = [t for r in results if wire_in <= r.day <= wire_out for t in r.transactions if t.account_number == account.account_number]
    assert [t.type for t in mine if t.pattern] == ["DEPOSIT", "WITHDRAWAL"]
    assert not [t for t in mine if t.type in ("BUY", "SELL")]
    assert all(t.pattern == "RAPID_MOVEMENT-1" for t in mine if t.method == "WIRE")


def test_a_frozen_account_cant_sell_to_raise_cash(world, market, calendar, fees, days):
    account = next(a for a in world.accounts if a.account_type == "TAXABLE" and not a.concentrated_ticker and not a.closes_on)
    schedule = Schedule(
        flows=(ScheduledFlow(account.account_number, days[5], "WITHDRAWAL", account.start_value, "WIRE"),),
        frozen=((account.account_number, days[5], days[5]),),
    )
    with pytest.raises(InsufficientCash):
        Ledger(world, market, calendar, fees, schedule).replay(days[5])


def test_a_missing_close_stops_the_replay(world, market, calendar, fees, days):
    broken = copy.deepcopy(market)
    del broken.closes[days[3]]["AAPL"]
    with pytest.raises(MissingClose, match="AAPL"):
        Ledger(world, broken, calendar, fees).replay(days[3])


def test_a_split_stops_the_replay(world, market, calendar, fees, days):
    broken = copy.deepcopy(market)
    broken.actions.append(Action("MSFT", days[8], "SPLIT", Decimal("2"), days[8]))
    ledger = Ledger(world, broken, calendar, fees)
    ledger.replay(days[7])
    with pytest.raises(SplitInWindow, match="MSFT"):
        ledger.replay(days[8])
