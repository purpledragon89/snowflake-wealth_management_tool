"""Model portfolios: what each risk profile holds, and the restrictions a policy statement can add.

Each profile splits an account into sleeves: individual stocks, held in equal weights, and the
four ETFs, which hold the broad US, international and bond parts (spec, 1), plus cash. A
concentrated position sits outside the sleeves and is never rebalanced.
"""

from __future__ import annotations

from decimal import Decimal

STOCKS = "STOCKS"
CASH = "CASH"
ETFS = ("SPY", "QQQ", "EFA", "AGG")

# Each sleeve's share of an account, by risk profile. Every row adds up to 1.
SLEEVES: dict[str, dict[str, Decimal]] = {
    profile: {sleeve: Decimal(weight) for sleeve, weight in weights.items()}
    for profile, weights in {
        "CONSERVATIVE": {STOCKS: "0.20", "SPY": "0.05", "QQQ": "0.00", "EFA": "0.10", "AGG": "0.60", CASH: "0.05"},
        "MODERATE": {STOCKS: "0.30", "SPY": "0.05", "QQQ": "0.05", "EFA": "0.10", "AGG": "0.45", CASH: "0.05"},
        "MODERATE_GROWTH": {STOCKS: "0.35", "SPY": "0.10", "QQQ": "0.05", "EFA": "0.15", "AGG": "0.30", CASH: "0.05"},
        "GROWTH": {STOCKS: "0.45", "SPY": "0.10", "QQQ": "0.10", "EFA": "0.15", "AGG": "0.15", CASH: "0.05"},
        "AGGRESSIVE": {STOCKS: "0.55", "SPY": "0.10", "QQQ": "0.10", "EFA": "0.17", "AGG": "0.05", CASH: "0.03"},
    }.items()
}
# How many individual stocks each account holds: about 15 holdings with the ETFs, plus cash.
STOCK_COUNT = 11

# Each profile's targets by asset class, in percent, as a policy statement writes them.
ASSET_CLASS_TARGETS: dict[str, dict[str, int]] = {
    profile: {
        "us_equity": int((s[STOCKS] + s["SPY"] + s["QQQ"]) * 100),
        "intl_equity": int(s["EFA"] * 100),
        "bonds": int(s["AGG"] * 100),
        "cash": int(s[CASH] * 100),
    }
    for profile, s in SLEEVES.items()
}

OBJECTIVES = {
    "CONSERVATIVE": "Preservation of capital with modest income",
    "MODERATE": "Income with some long-term growth",
    "MODERATE_GROWTH": "Long-term growth with moderate income",
    "GROWTH": "Long-term growth",
    "AGGRESSIVE": "Maximum long-term growth, accepting large swings in value",
}

# Restrictions a policy statement can carry, the sentence it uses, and the tickers they rule out.
RESTRICTIONS: dict[str, tuple[str, frozenset[str]]] = {
    "no_tobacco": ("No tobacco companies.", frozenset({"PM", "MO"})),
    "no_defense": ("No defense contractors.", frozenset({"LMT", "GD", "RTX", "BA"})),
}


def targets(profile: str, stocks: tuple[str, ...]) -> dict[str, Decimal]:
    """Each holding's target weight, for the part of the account outside any concentrated position."""
    sleeves = SLEEVES[profile]
    weights: dict[str, Decimal] = {}
    for stock in stocks:
        weights[stock] = sleeves[STOCKS] / len(stocks)
    for etf in ETFS:
        if sleeves[etf] > 0:
            weights[etf] = sleeves[etf]
    weights[CASH] = sleeves[CASH]
    return weights


def excluded(restriction: str | None) -> frozenset[str]:
    return RESTRICTIONS[restriction][1] if restriction else frozenset()
