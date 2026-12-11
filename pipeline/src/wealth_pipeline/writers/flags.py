"""The compliance system's two daily files: flags, and each flag's transactions (spec, 11).

Both files arrive every business day, usually holding only their header row, so the file names
can't show when a flag was raised (Decision 5). A flag arrives the business day after its
pattern's last transaction, and links only to that pattern's transactions, in its own account.
"""

from __future__ import annotations

from collections.abc import Sequence
from datetime import date
from decimal import Decimal

from wealth_pipeline import planted
from wealth_pipeline.sim.ledger import Txn
from wealth_pipeline.sim.patterns import PatternPlan

SOURCE = "compliance"
FLAGS_HEADER = [
    "flag_id", "account_number", "household_id", "pattern", "detected_on", "window_start", "window_end", "total_amount", "status",
]  # fmt: skip
LINKS_HEADER = ["flag_id", "transaction_id"]


def rows(
    seed: int, day: date, plan: PatternPlan, pattern_transactions: dict[str, Sequence[Txn]]
) -> tuple[list[list[str]], list[list[str]]]:
    """The day's flag rows and link rows. pattern_transactions holds each pattern's transactions so far."""
    flag_ids = plan.flag_ids()
    flags, links = [], []
    for pattern in plan.flagged():
        if pattern.detected_on != day:
            continue
        flag_id = flag_ids[pattern.key]
        transactions = sorted(pattern_transactions.get(pattern.key, ()), key=lambda t: t.transaction_id)
        if len(transactions) != len(pattern.flows):
            raise ValueError(f"{pattern.key} planned {len(pattern.flows)} transactions, but the ledger recorded {len(transactions)}")
        deposits = [t for t in transactions if t.type == "DEPOSIT"]
        total = sum((t.amount for t in deposits), start=Decimal("0.00"))
        flags.append(
            [
                flag_id,
                pattern.account_number,
                pattern.household_id,
                pattern.pattern,
                day.isoformat(),
                transactions[0].business_date.isoformat(),
                transactions[-1].business_date.isoformat(),
                f"{total:.2f}",
                "OPEN",
            ]
        )
        links.extend([flag_id, planted.flag_transaction_id(seed, flag_id, t.transaction_id)] for t in transactions)
    return sorted(flags), sorted(links)
