"""The loading rules, with a fake connection: no test reaches Snowflake.

COPY's report shapes here are the ones step 4's test recorded on the account (build plan, step 4).
"""

from datetime import date

import pytest

from wealth_pipeline import delivery, snowflake_io
from wealth_pipeline.snowflake_io import CopyResult, LoadTarget

DAY = date(2026, 3, 9)
PRICES = delivery.DeliveredFile("yahoo/prices/2026-03-09/prices_2026-03-09_v1.csv.gz", "prices", DAY, 1, 103)
ACTIONS = delivery.DeliveredFile("yahoo/actions/2026-03-09/actions_2026-03-09_v1.csv.gz", "actions", DAY, 1, 0)


class FakeCursor:
    def __init__(self, connection):
        self.connection = connection
        self.description = None
        self._rows = []

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def execute(self, sql, params=None):
        self.connection.statements.append((sql, params))
        rows = self.connection.respond(sql, params)
        if rows is None:
            self.description = None
            self._rows = []
        else:
            names = list(rows[0]) if rows else ["status"]
            self.description = [(name.upper(),) for name in names]
            self._rows = [tuple(row[name] for name in names) for row in rows]

    def executemany(self, sql, seq):
        self.connection.statements.append((sql, list(seq)))

    def fetchall(self):
        return self._rows


class FakeConnection:
    """Answers each statement with the first scripted reply whose key appears in the SQL."""

    def __init__(self, replies=None):
        self.replies = replies or {}
        self.statements = []

    def cursor(self):
        return FakeCursor(self)

    def respond(self, sql, params):
        for key, rows in self.replies.items():
            if key in sql:
                return rows(sql, params) if callable(rows) else rows
        return None

    def sql_containing(self, text):
        return [sql for sql, _ in self.statements if text in sql]


def copy_row(path, status, parsed=None, loaded=None, error=None):
    return {
        "file": f"batch_stage/{path}",
        "status": status,
        "rows_parsed": parsed,
        "rows_loaded": loaded,
        "error_limit": 1,
        "errors_seen": 0 if error is None else 1,
        "first_error": error,
    }


# -- SQL text ----------------------------------------------------------------------------


def test_csv_copy_matches_by_header_name_and_skips_bad_files():
    sql = snowflake_io.copy_sql(snowflake_io.TARGETS[("yahoo", "prices")], [PRICES.stage_path])
    assert sql.startswith("COPY INTO WEALTH.BRONZE.YAHOO_PRICES\n  FROM @WEALTH.LANDING.BATCH_STAGE\n")
    assert f"FILES = ('{PRICES.stage_path}')" in sql
    assert "FORMAT_NAME = 'WEALTH.LANDING.CSV_WITH_HEADER'" in sql
    assert "MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE" in sql
    assert "_file_name = METADATA$FILENAME" in sql and "_loaded_at = METADATA$START_SCAN_TIME" in sql
    assert sql.endswith("ON_ERROR = SKIP_FILE")


def test_json_copy_loads_each_line_into_raw_with_the_file_columns():
    path = "crm/clients/2026-03-09/clients_2026-03-09_v1.json.gz"
    sql = snowflake_io.copy_sql(snowflake_io.TARGETS[("crm", "clients")], [path])
    assert sql.startswith("COPY INTO WEALTH.BRONZE.CRM_CLIENTS (raw, _file_name, _file_row_number,")
    assert "SELECT $1, METADATA$FILENAME" in sql
    assert "FORMAT_NAME = 'WEALTH.LANDING.JSON_LINES'" in sql
    assert "MATCH_BY_COLUMN_NAME" not in sql


@pytest.mark.parametrize(
    "path",
    [
        "yahoo/prices/2026-03-09/prices.csv.gz",
        "yahoo/prices/2026-03-09/prices_2026-03-09_v1.csv.gz'); DROP TABLE x; --",
        "/yahoo/prices/2026-03-09/prices_2026-03-09_v1.csv.gz",
        "zz_test/prices_good.csv.gz",
    ],
)
def test_only_delivered_paths_go_into_sql(path):
    with pytest.raises(ValueError, match="isn't a stage path"):
        snowflake_io.copy_sql(snowflake_io.TARGETS[("yahoo", "prices")], [path])


def test_copy_needs_a_file():
    with pytest.raises(ValueError, match="at least one file"):
        snowflake_io.copy_sql(snowflake_io.TARGETS[("yahoo", "prices")], [])


def test_every_bronze_batch_table_has_a_target():
    tables = {target.table for target in snowflake_io.TARGETS.values()}
    assert tables == {
        "YAHOO_PRICES", "YAHOO_ACTIONS", "CUSTODIAN_ACCOUNTS", "CUSTODIAN_POSITIONS", "CUSTODIAN_TRANSACTIONS",
        "COMPLIANCE_FLAGS", "COMPLIANCE_FLAG_TRANSACTIONS", "CRM_CLIENTS", "CRM_HOUSEHOLDS", "CRM_ADVISORS",
        "CRM_BRANCHES", "CRM_NOTES", "PHONE_CALLS",
    }  # fmt: skip


# -- COPY's report -------------------------------------------------------------------------


def test_copy_report_is_keyed_by_the_manifest_path():
    results = snowflake_io.parse_copy_rows([copy_row(PRICES.stage_path, "LOADED", 103, 103)])
    assert list(results) == [PRICES.stage_path]
    assert results[PRICES.stage_path] == CopyResult(PRICES.stage_path, "LOADED", 103, 103, None)


def test_copy_report_trims_the_first_error():
    error = "Error with CSV header: header defined 8 columns while data contains 3 columns. \n"
    results = snowflake_io.parse_copy_rows([copy_row(PRICES.stage_path, "LOAD_FAILED", 2, 0, error)])
    assert results[PRICES.stage_path].first_error == error.strip()


@pytest.mark.parametrize(
    ("error", "expected"),
    [
        ("Numeric value '123-45-6789' is not recognized", "Numeric value '…' is not recognized"),
        ("Numeric value 'O'Reilly' is not recognized", "Numeric value '…' is not recognized"),
        (
            "Timestamp 'x' is not recognized in column '\"ACCOUNTS\"[\"OPENED_ON\":4]'",
            "Timestamp '…'",
        ),
        ("String 'Dana Whitfield, 555-0142", "String '…"),
        ("header defined 8 columns while data contains 3 columns", "header defined 8 columns while data contains 3 columns"),
    ],
)
def test_copy_report_drops_quoted_values_from_the_first_error(error, expected):
    results = snowflake_io.parse_copy_rows([copy_row(PRICES.stage_path, "LOAD_FAILED", 1, 0, error)])
    assert results[PRICES.stage_path].first_error == expected


def test_zero_files_processed_reports_nothing():
    assert snowflake_io.parse_copy_rows([{"status": "Copy executed with 0 files processed."}]) == {}


# -- From COPY's report to the audit -----------------------------------------------------------


def plan(*results, files=(PRICES,)):
    return snowflake_io.plan_audit("yahoo", files, {r.file: r for r in results}, "run-1")


def test_a_full_load_is_loaded():
    audit = plan(CopyResult(PRICES.stage_path, "LOADED", 103, 103, None))
    (row,) = audit.rows
    assert (row.status, row.rows_expected, row.rows_parsed, row.rows_loaded) == ("LOADED", 103, 103, 103)
    assert (row.file_name, row.source, row.entity, row.business_date, row.file_version, row.flow_run_id) == (
        PRICES.stage_path, "yahoo", "prices", DAY, 1, "run-1",
    )  # fmt: skip


def test_fewer_rows_than_the_manifest_is_truncated():
    (row,) = plan(CopyResult(PRICES.stage_path, "LOADED", 60, 60, None)).rows
    assert row.status == "TRUNCATED"


def test_a_header_only_file_is_loaded_with_zero_rows():
    (row,) = plan(CopyResult(ACTIONS.stage_path, "LOADED", 0, 0, None), files=(ACTIONS,)).rows
    assert (row.status, row.rows_loaded) == ("LOADED", 0)


def test_a_skipped_file_is_rejected_with_its_error():
    (row,) = plan(CopyResult(PRICES.stage_path, "LOAD_FAILED", 2, 0, "header defined 8 columns")).rows
    assert (row.status, row.rows_loaded, row.first_error) == ("REJECTED", 0, "header defined 8 columns")


def test_a_file_loaded_before_waits_for_a_lookup():
    audit = plan(CopyResult(PRICES.stage_path, "LOAD_SKIPPED", 0, 0, "File was loaded before."))
    assert audit.rows == () and audit.loaded_before == (PRICES,)


@pytest.mark.parametrize("results", [(), (CopyResult(PRICES.stage_path, "PARTIALLY_LOADED", 103, 50, "x"),)])
def test_a_missing_or_partial_result_stops(results):
    with pytest.raises(snowflake_io.UnexpectedCopyResult):
        plan(*results)


def test_a_file_already_audited_gets_no_new_row():
    rows, statuses = snowflake_io.resolve_loaded_before("yahoo", [PRICES], {PRICES.stage_path: {"LOADED"}}, {})
    assert rows == [] and statuses == {PRICES.stage_path: "LOADED"}


def test_a_file_audited_as_truncated_stays_truncated():
    rows, statuses = snowflake_io.resolve_loaded_before("yahoo", [PRICES], {PRICES.stage_path: {"TRUNCATED"}}, {})
    assert rows == [] and statuses == {PRICES.stage_path: "TRUNCATED"}


def test_a_run_that_stopped_before_its_audit_is_audited_from_bronze():
    rows, statuses = snowflake_io.resolve_loaded_before("yahoo", [PRICES], {}, {PRICES.stage_path: 103}, "run-2")
    (row,) = rows
    assert (row.status, row.rows_loaded, row.rows_parsed, row.flow_run_id) == ("LOADED", 103, None, "run-2")
    assert statuses == {PRICES.stage_path: "LOADED"}


def test_a_run_that_stopped_before_its_audit_with_rows_missing_is_truncated():
    rows, _ = snowflake_io.resolve_loaded_before("yahoo", [PRICES], {PRICES.stage_path: {"REJECTED"}}, {})
    assert rows[0].status == "TRUNCATED" and rows[0].rows_loaded == 0


# -- The whole load, with a fake connection ---------------------------------------------------


def write_files(out_dir, *files):
    for file in files:
        delivery.write_atomic(out_dir / file.stage_path, b"x")


def put_reply(sql, params):
    return [{"source": "x", "target": "x", "status": "UPLOADED", "message": ""}]


def test_copy_and_audit_loads_each_table_and_writes_the_audit(tmp_path):
    write_files(tmp_path, PRICES, ACTIONS)
    manifest = delivery.Manifest("yahoo", DAY, (PRICES, ACTIONS))

    def copy_reply(sql, params):
        if "YAHOO_PRICES" in sql:
            return [copy_row(PRICES.stage_path, "LOADED", 103, 103)]
        return [copy_row(ACTIONS.stage_path, "LOADED", 0, 0)]

    ingest = FakeConnection({"PUT ": put_reply, "COPY INTO": copy_reply})
    transform = FakeConnection()
    statuses = snowflake_io.copy_and_audit(ingest, transform, tmp_path, [manifest], "run-1")

    assert statuses == {PRICES.stage_path: "LOADED", ACTIONS.stage_path: "LOADED"}
    puts = ingest.sql_containing("PUT ")
    assert len(puts) == 2 and all("OVERWRITE = FALSE" in sql and "AUTO_COMPRESS = FALSE" in sql for sql in puts)
    assert "@WEALTH.LANDING.BATCH_STAGE/yahoo/prices/2026-03-09/" in puts[0]
    assert len(ingest.sql_containing("COPY INTO")) == 2
    (insert_sql, values) = [s for s in ingest.statements if "INSERT INTO WEALTH.BRONZE.LOAD_AUDIT" in s[0]][0]
    assert "CURRENT_TIMESTAMP()" in insert_sql
    assert [v[5] for v in values] == ["LOADED", "LOADED"]
    assert transform.statements == []


def test_copy_and_audit_raises_when_a_file_is_rejected_but_still_audits(tmp_path):
    write_files(tmp_path, PRICES)
    manifest = delivery.Manifest("yahoo", DAY, (PRICES,))
    ingest = FakeConnection(
        {"PUT ": put_reply, "COPY INTO": [copy_row(PRICES.stage_path, "LOAD_FAILED", 1, 0, "bad gzip")]}
    )
    with pytest.raises(snowflake_io.LoadIncomplete) as raised:
        snowflake_io.copy_and_audit(ingest, FakeConnection(), tmp_path, [manifest])
    assert raised.value.statuses == {PRICES.stage_path: "REJECTED"}
    assert ingest.sql_containing("INSERT INTO WEALTH.BRONZE.LOAD_AUDIT")


def test_copy_and_audit_looks_up_a_file_loaded_before(tmp_path):
    write_files(tmp_path, PRICES)
    manifest = delivery.Manifest("yahoo", DAY, (PRICES,))
    ingest = FakeConnection(
        {"PUT ": put_reply, "COPY INTO": [copy_row(PRICES.stage_path, "LOAD_SKIPPED", 0, 0, "File was loaded before.")]}
    )
    transform = FakeConnection(
        {
            "FROM WEALTH.BRONZE.LOAD_AUDIT": [],
            "FROM WEALTH.BRONZE.YAHOO_PRICES": [{"_file_name": PRICES.stage_path, "row_count": 103}],
        }
    )
    statuses = snowflake_io.copy_and_audit(ingest, transform, tmp_path, [manifest])
    assert statuses == {PRICES.stage_path: "LOADED"}
    (_, values) = [s for s in ingest.statements if "INSERT INTO" in s[0]][0]
    assert values[0][5] == "LOADED" and values[0][8] == 103


def test_a_rerun_of_audited_files_writes_no_audit_rows(tmp_path):
    write_files(tmp_path, PRICES)
    manifest = delivery.Manifest("yahoo", DAY, (PRICES,))
    ingest = FakeConnection(
        {"PUT ": put_reply, "COPY INTO": [copy_row(PRICES.stage_path, "LOAD_SKIPPED", 0, 0, "File was loaded before.")]}
    )
    transform = FakeConnection({"FROM WEALTH.BRONZE.LOAD_AUDIT": [{"file_name": PRICES.stage_path, "status": "LOADED"}]})
    snowflake_io.copy_and_audit(ingest, transform, tmp_path, [manifest])
    assert not ingest.sql_containing("INSERT INTO")
    assert not transform.sql_containing("YAHOO_PRICES")


def test_a_file_missing_locally_stops_before_any_upload(tmp_path):
    manifest = delivery.Manifest("yahoo", DAY, (PRICES,))
    ingest = FakeConnection()
    with pytest.raises(FileNotFoundError):
        snowflake_io.copy_and_audit(ingest, FakeConnection(), tmp_path, [manifest])
    assert ingest.statements == []


def test_stage_lookup_lists_each_folder_once():
    other_day = "yahoo/prices/2026-03-10/prices_2026-03-10_v1.csv.gz"
    ingest = FakeConnection({"LIST @": [{"name": f"batch_stage/{PRICES.stage_path}", "size": 1}]})
    present = snowflake_io.stage_paths_present(ingest, [PRICES.stage_path, other_day, ACTIONS.stage_path])
    assert present == {PRICES.stage_path}
    assert ingest.sql_containing("LIST @") == [
        "LIST @WEALTH.LANDING.BATCH_STAGE/yahoo/actions/",
        "LIST @WEALTH.LANDING.BATCH_STAGE/yahoo/prices/",
    ]


def test_connect_needs_the_account_and_a_key(tmp_path):
    from wealth_pipeline.config import Settings

    with pytest.raises(snowflake_io.MissingSetting, match="SNOWFLAKE_ACCOUNT"):
        snowflake_io.connect(Settings(_env_file=None, snowflake_account=""), snowflake_io.Service.INGEST)
    settings = Settings(_env_file=None, snowflake_account="org-acct", svc_ingest_key=tmp_path / "missing.p8")
    with pytest.raises(snowflake_io.MissingSetting, match="missing.p8"):
        snowflake_io.connect(settings, snowflake_io.Service.INGEST)


def test_load_target_names_its_bronze_table():
    assert LoadTarget("YAHOO_PRICES", "csv").qualified_table == "WEALTH.BRONZE.YAHOO_PRICES"
