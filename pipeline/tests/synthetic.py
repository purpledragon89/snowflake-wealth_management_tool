"""Made-up market data for the simulation tests: a seeded random walk in whole cents, and a few
dividends. No real price is ever committed (design plan, Decision 7)."""

from __future__ import annotations

import random
from datetime import date
from decimal import Decimal

from wealth_pipeline.sim.ledger import Action, Market
from wealth_pipeline.trading_calendar import TradingCalendar

# Made-up dividends: (ticker, the index of its ex-dividend date in the history, amount).
DIVIDENDS = (("AAPL", 20, "0.26"), ("JNJ", 30, "1.30"), ("AGG", 15, "0.31"), ("AGG", 36, "0.32"), ("SPY", 70, "1.80"))
SEEN_LATE = 3  # trading days after the ex-dividend date that a late dividend first appears


def synthetic_market(calendar: TradingCalendar, days: list[date], tickers: list[str], seed: int = 7) -> Market:
    market = Market()
    prices = {}
    for ticker in tickers:
        r = random.Random(f"{seed}|start|{ticker}")
        prices[ticker] = Decimal(str(round(r.uniform(20, 500), 2)))
    for i, day in enumerate(days):
        closes = {}
        for ticker in tickers:
            if i:
                r = random.Random(f"{seed}|{ticker}|{day}")
                move = Decimal(str(round(r.gauss(0.0004, 0.015), 5)))
                prices[ticker] = max(Decimal("1.00"), (prices[ticker] * (1 + move)).quantize(Decimal("0.01")))
            closes[ticker] = prices[ticker]
        market.closes[day] = closes

    for ticker, index, amount in DIVIDENDS:
        ex_date = days[index]
        # Each day's file shows the dividend from its ex-dividend date, or a few days late for
        # JNJ, through the ten trading days after it.
        first_seen = index + (SEEN_LATE if ticker == "JNJ" else 0)
        for seen in days[first_seen : index + 10]:
            market.actions.append(Action(ticker, ex_date, "DIVIDEND", Decimal(amount), seen))
    return market
