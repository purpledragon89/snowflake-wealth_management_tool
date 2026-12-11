"""Steps 9 and 10: the custodian, CRM and compliance files, the planted problems and the patterns.

One full generation of the 126 history days, on made-up prices, feeds most tests.
"""

import csv
import gzip
import json
from collections import Counter
from datetime import date
from decimal import Decimal

import pytest
from synthetic import synthetic_market

from wealth_pipeline import delivery, planted, universe
from wealth_pipeline.config import Settings
from wealth_pipeline.fees import FeeSchedule
from wealth_pipeline.generate import SOURCES, Generator, expected_paths
from wealth_pipeline.sim import patterns
from wealth_pipeline.sim.crm_changes import DANA_REASSESSED, CrmHistory
from wealth_pipeline.world import load_world
from wealth_pipeline.world.build import ADVISOR_A
from wealth_pipeline.writers import custodian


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


def make_generator(world, market, calendar, settings, days):
    return Generator(world, market, calendar, FeeSchedule.from_file(settings.fee_schedule_file), days)


@pytest.fixture(scope="module")
def generated(tmp_path_factory, world, market, calendar, settings, days):
    """Every history day's files, and every day's ledger result."""
    out_dir = tmp_path_factory.mktemp("out")
    generator = make_generator(world, market, calendar, settings, days)
    results, manifests = {}, {}
    for day in days:
        generator.advance(day)
        manifests[day] = generator.write(out_dir)
        results[day] = generator.result
    return out_dir, generator, results, manifests


def read_csv(path):
    with gzip.open(path, "rt", encoding="utf-8", newline="") as file:
        return list(csv.DictReader(file))


def read_json(path):
    with gzip.open(path, "rt", encoding="utf-8") as file:
        return [json.loads(line) for line in file]


def all_transactions(results):
    return [t for r in results.values() if r for t in r.transactions]


# -- files and manifests ---------------------------------------------------------------------------


def test_every_day_has_every_file(generated, calendar, days):
    out_dir, _, _, manifests = generated
    for day in days:
        listed = sorted(f.stage_path for m in manifests[day] for f in m.files)
        assert listed == expected_paths(day, calendar)
        for source in SOURCES:
            assert delivery.is_written(out_dir, source, day)


def test_manifests_match_the_rows_written(generated):
    out_dir, _, _, manifests = generated
    for day_manifests in manifests.values():
        for manifest in day_manifests:
            for file in manifest.files:
                path = out_dir / file.stage_path
                rows = read_json(path) if file.stage_path.endswith(".json.gz") else read_csv(path)
                assert len(rows) == file.rows, file.stage_path


def test_a_rerun_gives_byte_identical_files(generated, world, market, calendar, settings, days, tmp_path):
    out_dir, _, _, _ = generated
    generator = make_generator(world, market, calendar, settings, days)
    for day in (days[0], days[1], days[60]):
        generator.advance_to(day)
        for manifest in generator.write(tmp_path):
            for file in manifest.files:
                assert (tmp_path / file.stage_path).read_bytes() == (out_dir / file.stage_path).read_bytes(), file.stage_path
            path = delivery.manifest_path(tmp_path, manifest.source, day)
            assert path.read_bytes() == delivery.manifest_path(out_dir, manifest.source, day).read_bytes()


def test_the_first_day_holds_everything(generated, world, days):
    out_dir, _, _, _ = generated
    day = days[0]
    accounts = read_csv(out_dir / delivery.stage_path("custodian", "accounts", day, 1, "csv.gz"))
    assert len(accounts) == sum(1 for a in world.accounts if a.opened_on <= day)
    assert read_csv(out_dir / delivery.stage_path("custodian", "transactions", day, 1, "csv.gz")) == []
    clients = read_json(out_dir / delivery.stage_path("crm", "clients", day, 1, "json.gz"))
    assert len(clients) == len(world.clients)
    assert len(read_json(out_dir / delivery.stage_path("crm", "households", day, 1, "json.gz"))) == 110
    assert len(read_json(out_dir / delivery.stage_path("crm", "advisors", day, 1, "json.gz"))) == 8
    assert len(read_json(out_dir / delivery.stage_path("crm", "branches", day, 1, "json.gz"))) == 2


def test_the_whitfield_records_match_the_samples(generated, days):
    out_dir, _, _, _ = generated
    day = days[0]
    accounts = {r["account_number"]: r for r in read_csv(out_dir / delivery.stage_path("custodian", "accounts", day, 1, "csv.gz"))}
    joint = accounts["8812-4471-12"]
    assert (joint["custodian_id"], joint["client_id"], joint["account_type"], joint["opened_on"]) == ("CUST-A", "", "JOINT", "2015-02-17")
    assert joint["updated_at"] == f"{day}T06:00:00Z"
    clients = {r["client_id"]: r for r in read_json(out_dir / delivery.stage_path("crm", "clients", day, 1, "json.gz"))}
    dana = clients["CL-000123"]
    assert list(dana) == [
        "client_id", "household_id", "first_name", "last_name", "dob", "tax_id", "email", "phone_area_code", "phone_number",
        "tax_filing_status", "risk_tolerance", "beneficiaries", "kyc", "advisor_id", "op", "updated_at",
    ]  # fmt: skip
    assert (dana["tax_id"], dana["advisor_id"], dana["op"]) == ("900-12-3456", "ADV-007", "upsert")
    assert dana["beneficiaries"] == [
        {"name": "Sam Whitfield", "relationship": "child", "pct": 50},
        {"name": "Alex Whitfield", "relationship": "child", "pct": 50},
    ]


# -- planted problems -------------------------------------------------------------------------------


def test_money_is_text_from_the_export_change(generated, days):
    out_dir, _, _, _ = generated
    for day in days:
        rows = read_csv(out_dir / delivery.stage_path("custodian", "positions", day, 1, "csv.gz"))
        texts = [r["market_value"].startswith("$") for r in rows]
        assert all(texts) if day >= planted.MONEY_AS_TEXT_FROM else not any(texts), day
    late = read_csv(out_dir / delivery.stage_path("custodian", "positions", days[-1], 1, "csv.gz"))
    cash = next(r for r in late if r["ticker"] == "CASH")
    assert "$" not in cash["quantity"] and cash["cost_basis_total"].startswith("$")


def test_closed_positions_are_left_in_the_file_as_zero_rows(generated, days):
    out_dir, _, results, _ = generated
    planted_zero = 0
    for day in days[1:]:
        rows = read_csv(out_dir / delivery.stage_path("custodian", "positions", day, 1, "csv.gz"))
        zeros = {(r["account_number"], r["ticker"]) for r in rows if r["quantity"] == "0"}
        assert zeros == set(results[day].closed_positions), day
        planted_zero += len(zeros)
    assert planted_zero >= 40  # three accounts close, each selling every holding


def test_transaction_problems_match_planted(generated, world, settings):
    out_dir, _, results, _ = generated
    tickers = set(universe.tickers(settings.universe_file))
    sent_wrong_sign = sent_variant = 0
    by_id = {t.transaction_id: t for t in all_transactions(results)}
    for day, result in results.items():
        if result is None:
            continue
        for row in read_csv(out_dir / delivery.stage_path("custodian", "transactions", day, 1, "csv.gz")):
            txn = by_id[row["transaction_id"]]
            amount = Decimal(row["amount"])
            if amount != txn.amount:
                assert amount == -txn.amount and txn.amount < 0
                sent_wrong_sign += 1
            if row["ticker"] and row["ticker"] not in tickers:
                sent_variant += 1
            assert row["office_code"] + "-" + row["account_no"] == txn.account_number
    counts = custodian.planted_counts(world, all_transactions(results))
    assert sent_wrong_sign == counts["wrong_sign"] > 0
    assert sent_variant == counts["ticker_variant"] > 0


def test_household_ids_arrive_in_variants(generated, days):
    out_dir, _, _, _ = generated
    rows = read_csv(out_dir / delivery.stage_path("custodian", "accounts", days[0], 1, "csv.gz"))
    variants = [r["household_id"] for r in rows if not r["household_id"].startswith("HH-")]
    assert variants
    assert all(v.startswith("HH") and v[2:].isdigit() or v.startswith("hh-") for v in variants)


def test_crm_dates_and_labels_arrive_in_several_forms(generated, days):
    out_dir, _, _, _ = generated
    clients = read_json(out_dir / delivery.stage_path("crm", "clients", days[0], 1, "json.gz"))
    dobs = [c["dob"] for c in clients]
    assert any("/" in d for d in dobs) and any("," in d for d in dobs) and any(len(d) == 10 and d[4] == "-" for d in dobs)
    labels = Counter(c["risk_tolerance"]["profile"] for c in clients)
    assert len(labels) > 5
    assert all(c["kyc"]["verified_on"] is None for c in clients if c["kyc"]["status"] == "pending")


def test_the_restated_file_arrives_with_the_next_days_files(generated, calendar):
    out_dir, _, _, manifests = generated
    arrives = calendar.next_trading_day(planted.RESTATED_DATE)
    custodian_manifest = next(m for m in manifests[arrives] if m.source == "custodian")
    v2 = [f for f in custodian_manifest.files if f.version == 2]
    assert [f.stage_path for f in v2] == [f"custodian/positions/{planted.RESTATED_DATE}/positions_{planted.RESTATED_DATE}_v2.csv.gz"]
    v1_rows = read_csv(out_dir / delivery.stage_path("custodian", "positions", planted.RESTATED_DATE, 1, "csv.gz"))
    v2_rows = read_csv(out_dir / v2[0].stage_path)
    assert len(v1_rows) == len(v2_rows)
    different = [(a, b) for a, b in zip(v1_rows, v2_rows, strict=True) if a != b]
    assert len(different) == 1
    v1_row, v2_row = different[0]
    assert {k for k in v1_row if v1_row[k] != v2_row[k]} == {"cost_basis_total"}


# -- patterns and flags -----------------------------------------------------------------------------


def structuring_accounts(transactions, days):
    """Accounts with 3 or more MONEY_ORDER deposits of $9,000 to $9,900 within five business days."""
    found = set()
    money_orders = [t for t in transactions if t.type == "DEPOSIT" and t.method == "MONEY_ORDER" and 9000 <= t.amount <= 9900]
    for t in money_orders:
        start = days.index(t.business_date)
        window = set(days[start : start + 5])
        same = [m for m in money_orders if m.account_number == t.account_number and m.business_date in window]
        if len(same) >= 3:
            found.add(t.account_number)
    return found


def rapid_movement_accounts(transactions, days):
    """Accounts with a WIRE in of $150,000 or more, then a WIRE out of 90% of it within three business days, no trades between."""
    found = set()
    for t in transactions:
        if t.type != "DEPOSIT" or t.method != "WIRE" or t.amount < 150_000:
            continue
        start = days.index(t.business_date)
        window = set(days[start : start + 4])
        mine = [m for m in transactions if m.account_number == t.account_number and m.business_date in window]
        for out in mine:
            if out.type == "WITHDRAWAL" and out.method == "WIRE" and -out.amount >= Decimal("0.9") * t.amount:
                between = [m for m in mine if t.business_date <= m.business_date <= out.business_date and m.type in ("BUY", "SELL")]
                if not between:
                    found.add(t.account_number)
    return found


def test_each_pattern_meets_its_definition_and_nothing_else_does(generated, days):
    _, generator, results, _ = generated
    transactions = all_transactions(results)
    plan = generator.plan
    by_kind = {kind: {p.account_number for p in plan.patterns if p.pattern == kind} for kind in patterns.COUNTS}
    assert structuring_accounts(transactions, days) == by_kind[patterns.STRUCTURING]
    assert rapid_movement_accounts(transactions, days) == by_kind[patterns.RAPID_MOVEMENT]
    for decoy in by_kind[patterns.DECOY]:
        wire = next(t for t in transactions if t.account_number == decoy and t.pattern)
        next_day = days[days.index(wire.business_date) + 1]
        bought = [t for t in transactions if t.account_number == decoy and t.business_date == next_day and t.type == "BUY"]
        assert bought, "a decoy's wire is invested the next trading day"
    assert Counter(p.pattern for p in plan.patterns) == patterns.COUNTS


def test_flags_link_only_to_their_own_accounts_transactions(generated, world, days):
    out_dir, generator, results, _ = generated
    by_id = {t.transaction_id: t for t in all_transactions(results)}
    flags, links = [], []
    for day in days:
        flags += read_csv(out_dir / delivery.stage_path("compliance", "flags", day, 1, "csv.gz"))
        links += read_csv(out_dir / delivery.stage_path("compliance", "flag_transactions", day, 1, "csv.gz"))
    assert len(flags) == 7
    assert [f["flag_id"] for f in sorted(flags, key=lambda f: f["flag_id"])] == [f"FL-{n:04d}" for n in range(1, 8)]
    accounts = {f["flag_id"]: f["account_number"] for f in flags}
    compact = 0
    for link in links:
        transaction_id = link["transaction_id"]
        if "-" not in transaction_id:
            compact += 1
            transaction_id = f"{transaction_id[:2]}-{transaction_id[2:10]}-{transaction_id[10:]}"
        assert by_id[transaction_id].account_number == accounts[link["flag_id"]]
    assert compact > 0
    for flag in flags:
        detected = date.fromisoformat(flag["detected_on"])
        assert date.fromisoformat(flag["window_end"]) < detected
        assert flag["status"] == "OPEN"
    flagged_households = {f["household_id"] for f in flags}
    assert any(world.household(h).primary_advisor_id == ADVISOR_A for h in flagged_households)


def test_a_flags_file_arrives_every_day_even_when_empty(generated, days):
    out_dir, _, _, _ = generated
    empty = 0
    for day in days:
        path = out_dir / delivery.stage_path("compliance", "flags", day, 1, "csv.gz")
        assert path.is_file()
        with gzip.open(path, "rt") as file:
            if file.read() == "flag_id,account_number,household_id,pattern,detected_on,window_start,window_end,total_amount,status\n":
                empty += 1
    assert empty == len(days) - 7


# -- CRM changes ------------------------------------------------------------------------------------


def test_later_crm_files_hold_only_changes(generated, days):
    out_dir, _, _, _ = generated
    changed, quiet = 0, 0
    for day in days[1:]:
        clients = read_json(out_dir / delivery.stage_path("crm", "clients", day, 1, "json.gz"))
        changed += len(clients)
        quiet += not clients
        assert all(c["updated_at"].startswith(day.isoformat()) for c in clients)
    assert 150 <= changed <= 350
    assert quiet > 0
    raw = gzip.decompress((out_dir / delivery.stage_path("crm", "branches", days[5], 1, "json.gz")).read_bytes())
    assert raw == b""


def test_a_duplicate_client_is_created_then_deleted(generated, days):
    out_dir, _, _, _ = generated
    records = [r for day in days[1:] for r in read_json(out_dir / delivery.stage_path("crm", "clients", day, 1, "json.gz"))]
    deletes = [r for r in records if r["op"] == "delete"]
    assert len(deletes) == 1
    created = [r for r in records if r["client_id"] == deletes[0]["client_id"] and r["op"] == "upsert"]
    assert len(created) == 1
    assert {k: v for k, v in deletes[0].items() if k not in ("op", "updated_at", "dob", "risk_tolerance", "kyc")} == {
        k: v for k, v in created[0].items() if k not in ("op", "updated_at", "dob", "risk_tolerance", "kyc")
    }


def test_dana_is_reassessed_on_the_first_daily_run(world, days, calendar):
    history = CrmHistory(world, days)
    day = days[1]
    while day <= DANA_REASSESSED:
        changes = history.advance(day)
        day = calendar.next_trading_day(day)
    dana = [c for c in changes if c.record_id == "CL-000123"]
    assert len(dana) == 1 and dana[0].kind == "risk"
    assert dana[0].record.risk_score == 58 and dana[0].record.risk_assessed_on == DANA_REASSESSED
    assert planted.crm_date(world.seed, "CL-000123", "assessed_on", DANA_REASSESSED, DANA_REASSESSED) == "Sep 8, 2026"
    assert planted.crm_date(world.seed, "CL-000123", "dob", DANA_REASSESSED, date(1961, 4, 9)) == "04/09/1961"
    assert planted.risk_label(world.seed, "CL-000123", DANA_REASSESSED, "MODERATE_GROWTH") == "Moderate Growth"


def test_every_fake_value_in_the_crm_files_is_safe(generated, days):
    out_dir, _, _, _ = generated
    for day in days[:: max(1, len(days) // 10)]:
        for client in read_json(out_dir / delivery.stage_path("crm", "clients", day, 1, "json.gz")):
            assert client["email"].endswith("@example.com")
            assert client["phone_number"].startswith("555-01")
            assert client["tax_id"].startswith("9") and int(client["tax_id"][4:6]) < 50


def test_amounts_are_written_with_cents(generated, days):
    out_dir, _, _, _ = generated
    rows = read_csv(out_dir / delivery.stage_path("custodian", "transactions", days[40], 1, "csv.gz"))
    assert rows
    for row in rows:
        assert len(row["amount"].split(".")[1]) == 2
        if row["price"]:
            assert 2 <= len(row["price"].split(".")[1]) <= 4
        assert row["trade_date"] == row["business_date"]
        assert len(row["trade_time"]) == 8



def test_gzip_headers_carry_no_time():
    # A modification time in the header would change the bytes on every rerun.
    assert delivery.jsonl_gz_bytes([{"a": 1}])[4:8] == b"\x00\x00\x00\x00"
