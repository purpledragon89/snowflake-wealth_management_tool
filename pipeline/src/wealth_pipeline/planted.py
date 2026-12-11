"""Every planted data-quality problem: which records, which format, how many (spec, Planted problems).

The ledger and the world hold clean values. The writers call these functions as they format
each value, so every planted value is chosen here and nowhere else. Each choice is seeded by the
record and the file's date, never by what else is in the file, so a rerun plants the same
problems in the same places.

The spec's dates move back 13 weeks (Decision 1): money becomes text from 2026-06-02, not
2026-09-01, and the restated positions file is 2026-08-21's, not 2026-11-20's.
"""

from __future__ import annotations

import csv
from datetime import date
from decimal import Decimal
from functools import lru_cache
from pathlib import Path

from wealth_pipeline import rng as rngs
from wealth_pipeline.config import REPO_DIR

# Positions: the custodian's export formats money as text from this date.
MONEY_AS_TEXT_FROM = date(2026, 6, 2)
# Positions: this date's file is restated as v2, which arrives with the next business day's files
# (Decision 2). v1 carries one wrong cost basis; v2 corrects it.
RESTATED_DATE = date(2026, 8, 21)

WRONG_SIGN_RATE = 0.01  # of transactions whose amount is negative
TICKER_VARIANT_RATE = 0.02  # of transactions with a ticker
SHARE_CLASS_VARIANT_RATE = 0.3  # of BRK-B and META transactions
HOUSEHOLD_ID_VARIANT_RATE = 0.05  # of custodian account rows
COMPACT_TRANSACTION_ID_RATE = 0.34  # of flag links
RISK_LABEL_VARIANT_RATE = 0.3  # of CRM client records
CRM_DATE_FORMATS = {"iso": 75, "slash": 15, "long": 10}
NOTE_PII_RATE = 0.1  # of notes and emails (Decision 6)
CALL_PII_RATE = 0.3  # of call transcripts, where the client verifies their identity (Decision 6)

LABEL_MAPS_FILE = REPO_DIR / "dbt" / "seeds" / "label_maps.csv"

# Values the samples in the README and the plans show, on the Whitfield records.
FIXED_CRM_FORMATS = {
    ("CL-000123", "dob", date(2026, 9, 8)): "slash",
    ("CL-000123", "assessed_on", date(2026, 9, 8)): "long",
}
FIXED_RISK_LABELS = {("CL-000123", date(2026, 9, 8)): "Moderate Growth"}


def _chance(seed: int, rate: float, *key: object) -> bool:
    return rngs.rng(seed, "planted", *key).random() < rate


# ------------------------------------------------------------------------------------------
# Custodian
# ------------------------------------------------------------------------------------------


def money(value: Decimal, business_date: date) -> str:
    """Plain, like 34677.00, until the export changed; then text, like $34,677.00."""
    if business_date >= MONEY_AS_TEXT_FROM:
        return f"${value:,.2f}" if value >= 0 else f"-${-value:,.2f}"
    return f"{value:.2f}"


def is_money_text(business_date: date) -> bool:
    return business_date >= MONEY_AS_TEXT_FROM


def amount_sign_flipped(seed: int, transaction_id: str, amount: Decimal) -> bool:
    """A few buys, withdrawals and fees arrive positive."""
    return amount < 0 and _chance(seed, WRONG_SIGN_RATE, "sign", transaction_id)


def ticker_variant(seed: int, transaction_id: str, ticker: str) -> str | None:
    """The ticker as sent, if it's sent wrong: ' aapl', BRK.B, brk/b or FB. None if sent right."""
    rate = SHARE_CLASS_VARIANT_RATE if ticker in ("BRK-B", "META") else TICKER_VARIANT_RATE
    r = rngs.rng(seed, "planted", "ticker", transaction_id)
    if r.random() >= rate:
        return None
    if ticker == "BRK-B":
        return r.choice(["BRK.B", "brk/b"])
    if ticker == "META":
        return "FB"
    return " " + ticker.lower()


def household_id_variant(seed: int, account_number: str, business_date: date, household_id: str) -> str | None:
    """HH45 or hh-00045 for HH-00045, on a few account rows. None if sent right."""
    r = rngs.rng(seed, "planted", "household", account_number, business_date)
    if r.random() >= HOUSEHOLD_ID_VARIANT_RATE:
        return None
    number = int(household_id.split("-")[1])
    return r.choice([f"HH{number}", household_id.lower()])


def restated_position(seed: int, keys: list[tuple[str, str]]) -> tuple[str, str]:
    """The (account, ticker) whose cost basis v1 of the restated date gets wrong."""
    choices = sorted(k for k in keys if k[1] != "CASH")
    return rngs.rng(seed, "planted", "restated").choice(choices)


def wrong_cost_basis(value: Decimal) -> Decimal:
    """v1's error: two digits swapped, a typical keying error, never equal to the right value."""
    text = f"{value:.2f}"
    digits = [i for i, ch in enumerate(text) if ch.isdigit()]
    for i, j in zip(digits, digits[1:]):
        if text[i] != text[j]:
            swapped = list(text)
            swapped[i], swapped[j] = swapped[j], swapped[i]
            return Decimal("".join(swapped))
    return value + Decimal("100.00")


# ------------------------------------------------------------------------------------------
# CRM
# ------------------------------------------------------------------------------------------


def crm_date_format(seed: int, record_id: str, field: str, file_date: date) -> str:
    fixed = FIXED_CRM_FORMATS.get((record_id, field, file_date))
    if fixed:
        return fixed
    r = rngs.rng(seed, "planted", "crm-date", record_id, field, file_date)
    keys = sorted(CRM_DATE_FORMATS)
    return r.choices(keys, weights=[CRM_DATE_FORMATS[k] for k in keys])[0]


def crm_date(seed: int, record_id: str, field: str, file_date: date, value: date | None) -> str | None:
    """2026-12-07, 12/07/2026 or Dec 7, 2026. The CRM always writes the month before the day."""
    if value is None:
        return None
    style = crm_date_format(seed, record_id, field, file_date)
    if style == "slash":
        return f"{value:%m/%d/%Y}"
    if style == "long":
        return f"{value:%b} {value.day}, {value.year}"
    return value.isoformat()


@lru_cache(maxsize=1)
def risk_labels(path: Path = LABEL_MAPS_FILE) -> dict[str, list[str]]:
    """Each risk profile code's labels from the label_maps seed, which silver uses to map them back."""
    labels: dict[str, list[str]] = {}
    with path.open(newline="", encoding="utf-8") as file:
        for row in csv.DictReader(file):
            if row["field"] == "risk_profile" and row["label"] != row["code"]:
                labels.setdefault(row["code"], []).append(row["label"])
    return {code: sorted(values) for code, values in labels.items()}


def risk_label(seed: int, client_id: str, file_date: date, code: str) -> str:
    """The profile as the CRM sends it: usually the code, sometimes Moderate Growth or MOD_GROWTH."""
    fixed = FIXED_RISK_LABELS.get((client_id, file_date))
    if fixed:
        return fixed
    r = rngs.rng(seed, "planted", "risk-label", client_id, file_date)
    if r.random() >= RISK_LABEL_VARIANT_RATE:
        return code
    return r.choice(risk_labels()[code])


# ------------------------------------------------------------------------------------------
# Compliance
# ------------------------------------------------------------------------------------------


def flag_transaction_id(seed: int, flag_id: str, transaction_id: str) -> str:
    """Some links send the ID without dashes: TR20260908000127."""
    if _chance(seed, COMPACT_TRANSACTION_ID_RATE, "compact", flag_id, transaction_id):
        return transaction_id.replace("-", "")
    return transaction_id


# ------------------------------------------------------------------------------------------
# Policy statements (writers/ips_pdf.py)
# ------------------------------------------------------------------------------------------

NUMBER_WORDS = {
    0: "zero", 5: "five", 10: "ten", 15: "fifteen", 20: "twenty", 25: "twenty-five", 30: "thirty", 35: "thirty-five",
    40: "forty", 45: "forty-five", 50: "fifty", 55: "fifty-five", 60: "sixty", 65: "sixty-five", 70: "seventy",
    75: "seventy-five", 80: "eighty", 85: "eighty-five", 90: "ninety", 95: "ninety-five", 100: "one hundred",
}  # fmt: skip
PERCENT_FORMS = ("percent", "fraction", "words")


def percent_form(seed: int, household_id: str, effective_date: date, row: str) -> str:
    """How one allocation row writes its percentage: 50%, 0.50 or fifty percent."""
    return rngs.rng(seed, "planted", "percent", household_id, effective_date, row).choice(PERCENT_FORMS)


def percent_text(value: int, form: str) -> str:
    if form == "fraction":
        return f"{value / 100:.2f}"
    if form == "words" and value in NUMBER_WORDS:
        return f"{NUMBER_WORDS[value]} percent"
    return f"{value}%"


# ------------------------------------------------------------------------------------------
# Notes (writers/notes.py, Decision 6)
# ------------------------------------------------------------------------------------------

PII_KINDS = ("tax_id", "account_number", "phone", "dob")


def note_pii(seed: int, note_id: str) -> bool:
    return _chance(seed, NOTE_PII_RATE, "note-pii", note_id)


def call_pii(seed: int, call_id: str) -> bool:
    return _chance(seed, CALL_PII_RATE, "call-pii", call_id)


def pii_text(seed: int, note_id: str, kind: str, values: dict[str, str]) -> str:
    """The PII value in one of several formats, such as 900 12 3456 or 900123456 for a tax ID."""
    r = rngs.rng(seed, "planted", "pii-format", note_id)
    if kind == "tax_id":
        digits = values["tax_id"].replace("-", "")
        return r.choice([values["tax_id"], f"{digits[:3]} {digits[3:5]} {digits[5:]}", digits])
    if kind == "account_number":
        number = values["account_number"]
        return r.choice([number, number.replace("-", ""), number.replace("-", " ")])
    if kind == "phone":
        area, local = values["phone_area_code"], values["phone_number"]
        return r.choice([f"({area}) {local}", f"{area}-{local}", f"{area}.{local.replace('-', '.')}", f"+1{area}{local.replace('-', '')}"])
    dob = date.fromisoformat(values["dob"])
    return r.choice([f"{dob:%m/%d/%Y}", dob.isoformat(), f"{dob:%B} {dob.day}, {dob.year}"])
