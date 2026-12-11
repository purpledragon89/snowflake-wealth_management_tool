"""Snowflake access for the pipeline: one connection per service user, PUT, COPY and the load audit.

Two service users, each with only the access its half of the work needs (design plan, Part C):

- The ingest service lists and writes the batch stage, runs COPY into bronze and writes
  LOAD_AUDIT. It can't read bronze.
- The transform service reads bronze, LOAD_AUDIT and silver, for the generators and for the
  audit's lookups. It can't write the batch stage.

How a manifest's files are loaded (copy_and_audit):

1. PUT each file with OVERWRITE = FALSE, so a file already on the stage stays as it was.
2. COPY each bronze table with an explicit FILES list, the files in the manifest for it.
3. Turn COPY's report into LOAD_AUDIT rows. What step 4's test showed COPY reports:
   - LOADED: the audit says LOADED, or TRUNCATED when the rows loaded differ from the
     manifest's count. A header-only file is LOADED with 0 rows.
   - LOAD_FAILED: the audit says REJECTED, with COPY's first error. Load history doesn't record
     the file, so the next run tries it again. The error loses its quoted text first: COPY quotes
     the value it couldn't read, which can be a client's data, and the audit is read more widely
     than bronze.
   - LOAD_SKIPPED, "File was loaded before.": a file an earlier run loaded. If the audit already
     has its LOADED or TRUNCATED row, nothing is written. If it has none, because the earlier run
     stopped between COPY and the audit, the file's rows are counted in bronze, which keeps them
     for good, and the audit row is written from that count.
4. Raise LoadIncomplete unless every file ends up LOADED.

COPY names a file batch_stage/ and then its path; the audit and _file_name use the path alone,
as the manifest does. Nothing here logs record contents: only paths, statuses and counts.
"""

from __future__ import annotations

import json
import logging
import re
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from datetime import date
from enum import Enum
from pathlib import Path
from typing import TYPE_CHECKING, Any

from wealth_pipeline import delivery
from wealth_pipeline.config import Settings

if TYPE_CHECKING:
    from snowflake.connector import SnowflakeConnection

log = logging.getLogger(__name__)

DATABASE = "WEALTH"
BATCH_STAGE = "WEALTH.LANDING.BATCH_STAGE"
DOCS_STAGE = "WEALTH.LANDING.DOCS_STAGE"
LOAD_AUDIT = "WEALTH.BRONZE.LOAD_AUDIT"
CSV_FORMAT = "WEALTH.LANDING.CSV_WITH_HEADER"
JSON_FORMAT = "WEALTH.LANDING.JSON_LINES"
# COPY puts the stage's name, lowercased, in front of each file's path.
COPY_FILE_PREFIX = "batch_stage/"
FIRST_ERROR_LIMIT = 1000

# A path the pipeline delivers: source/entity/date/entity_date_vN.csv.gz or .json.gz. Only paths
# that match are ever written into SQL, so a path can't carry a quote into a statement.
STAGE_PATH = re.compile(r"[a-z_]+/[a-z_]+/\d{4}-\d{2}-\d{2}/[a-z_]+_\d{4}-\d{2}-\d{2}_v\d+\.(csv|json)\.gz")


@dataclass(frozen=True)
class ServiceUser:
    user: str
    role: str
    warehouse: str


class Service(Enum):
    INGEST = ServiceUser("SVC_INGEST", "INGEST_SERVICE", "INGEST_WH")
    TRANSFORM = ServiceUser("SVC_TRANSFORM", "TRANSFORM_SERVICE", "TRANSFORM_WH")


class MissingSetting(Exception):
    """A setting the connection needs is empty, or a key file is missing."""


class LoadIncomplete(Exception):
    """Some of a date's files didn't load in full. The audit says which and why."""

    def __init__(self, message: str, statuses: dict[str, str]) -> None:
        super().__init__(message)
        self.statuses = statuses


class UnexpectedCopyResult(Exception):
    """COPY reported something the loading rules don't cover. A person needs to look."""


@dataclass(frozen=True)
class LoadTarget:
    table: str
    file_format: str  # "csv" or "json"

    @property
    def qualified_table(self) -> str:
        return f"{DATABASE}.BRONZE.{self.table}"


# Every (source, entity) the pipeline delivers, and the bronze table it loads into.
TARGETS: dict[tuple[str, str], LoadTarget] = {
    ("yahoo", "prices"): LoadTarget("YAHOO_PRICES", "csv"),
    ("yahoo", "actions"): LoadTarget("YAHOO_ACTIONS", "csv"),
    ("custodian", "accounts"): LoadTarget("CUSTODIAN_ACCOUNTS", "csv"),
    ("custodian", "positions"): LoadTarget("CUSTODIAN_POSITIONS", "csv"),
    ("custodian", "transactions"): LoadTarget("CUSTODIAN_TRANSACTIONS", "csv"),
    ("compliance", "flags"): LoadTarget("COMPLIANCE_FLAGS", "csv"),
    ("compliance", "flag_transactions"): LoadTarget("COMPLIANCE_FLAG_TRANSACTIONS", "csv"),
    ("crm", "clients"): LoadTarget("CRM_CLIENTS", "json"),
    ("crm", "households"): LoadTarget("CRM_HOUSEHOLDS", "json"),
    ("crm", "advisors"): LoadTarget("CRM_ADVISORS", "json"),
    ("crm", "branches"): LoadTarget("CRM_BRANCHES", "json"),
    ("crm", "notes"): LoadTarget("CRM_NOTES", "json"),
    ("phone", "calls"): LoadTarget("PHONE_CALLS", "json"),
}


# ------------------------------------------------------------------------------------------
# Connections
# ------------------------------------------------------------------------------------------


def connect(settings: Settings, service: Service) -> SnowflakeConnection:
    """A key-pair connection as the service user, with its role and warehouse."""
    if not settings.snowflake_account:
        raise MissingSetting("SNOWFLAKE_ACCOUNT is empty. Set it in pipeline/.env (build plan, step 5).")
    key = settings.svc_ingest_key if service is Service.INGEST else settings.svc_transform_key
    if not key.is_file():
        raise MissingSetting(f"{key} doesn't exist. Run snowflake/make_keys.sh, or fix the key path in pipeline/.env.")

    import snowflake.connector  # imported here, so modules that never connect don't pay for it

    user = service.value
    return snowflake.connector.connect(
        account=settings.snowflake_account,
        user=user.user,
        role=user.role,
        warehouse=user.warehouse,
        database=DATABASE,
        authenticator="SNOWFLAKE_JWT",
        private_key_file=str(key),
        application="wealth_pipeline",
        session_parameters={"QUERY_TAG": f"wealth_pipeline:{user.role.lower()}"},
    )


def query(conn: SnowflakeConnection, sql: str, params: Sequence[Any] | dict[str, Any] | None = None) -> list[dict[str, Any]]:
    """Runs one statement and returns its rows as dicts keyed by lowercase column name."""
    with conn.cursor() as cursor:
        cursor.execute(sql, params)
        if cursor.description is None:
            return []
        names = [column[0].lower() for column in cursor.description]
        return [dict(zip(names, row, strict=True)) for row in cursor.fetchall()]


def json_list(values: Iterable[str]) -> str:
    """A JSON array for ARRAY_CONTAINS(x::VARIANT, PARSE_JSON(%s)), so a list of any length is one bind."""
    return json.dumps(sorted(set(values)))


# ------------------------------------------------------------------------------------------
# The batch stage (ingest service)
# ------------------------------------------------------------------------------------------


def check_stage_path(path: str) -> str:
    if not STAGE_PATH.fullmatch(path):
        raise ValueError(f"{path!r} isn't a stage path the pipeline delivers, such as yahoo/prices/2026-03-09/prices_2026-03-09_v1.csv.gz")
    return path


def from_copy_name(name: str) -> str:
    """A path as COPY and LIST report it, batch_stage/yahoo/..., as the manifest writes it, yahoo/..."""
    if name.lower().startswith(COPY_FILE_PREFIX):
        return name[len(COPY_FILE_PREFIX) :]
    return name


def stage_paths_present(conn: SnowflakeConnection, paths: Sequence[str]) -> set[str]:
    """The paths, of those given, already on the batch stage. One LIST per source and entity."""
    paths = [check_stage_path(path) for path in paths]
    folders = sorted({"/".join(path.split("/")[:2]) for path in paths})
    present: set[str] = set()
    for folder in folders:
        for row in query(conn, f"LIST @{BATCH_STAGE}/{folder}/"):
            present.add(from_copy_name(row["name"]))
    return present & set(paths)


def put_files(conn: SnowflakeConnection, out_dir: Path, files: Sequence[delivery.DeliveredFile]) -> dict[str, str]:
    """PUTs each file to its folder on the batch stage, never overwriting. Returns each path's status.

    PUT reports UPLOADED, or SKIPPED for a file already on the stage, which keeps the stage's copy:
    a delivered file is never replaced, only followed by a new version.
    """
    statuses: dict[str, str] = {}
    for file in files:
        path = check_stage_path(file.stage_path)
        local = (out_dir / path).resolve()
        if not local.is_file():
            raise FileNotFoundError(f"{local} is in the manifest but not in {out_dir}")
        if "'" in str(local):
            raise ValueError(f"{local} has a quote in it, which PUT can't take")
        folder = path.rsplit("/", 1)[0]
        rows = query(conn, f"PUT 'file://{local}' @{BATCH_STAGE}/{folder}/ AUTO_COMPRESS = FALSE OVERWRITE = FALSE")
        statuses[path] = rows[0]["status"] if rows else "UNKNOWN"
    uploaded = sum(status == "UPLOADED" for status in statuses.values())
    log.info("PUT %d files: %d uploaded, %d already on the stage", len(statuses), uploaded, len(statuses) - uploaded)
    return statuses


# A policy statement's file name on the docs stage (build plan, step 13).
DOCUMENT_NAME = re.compile(r"ips_HH-\d{5}_\d{4}-\d{2}-\d{2}_v\d+\.pdf")


def put_documents(conn: SnowflakeConnection, paths: Sequence[Path]) -> dict[str, str]:
    """PUTs policy statement PDFs to the docs stage's ips/ folder, never overwriting. Returns each name's status."""
    statuses: dict[str, str] = {}
    for path in paths:
        local = path.resolve()
        if not DOCUMENT_NAME.fullmatch(local.name):
            raise ValueError(f"{local.name!r} isn't a policy statement name, such as ips_HH-00045_2026-03-02_v1.pdf")
        if "'" in str(local):
            raise ValueError(f"{local} has a quote in it, which PUT can't take")
        rows = query(conn, f"PUT 'file://{local}' @{DOCS_STAGE}/ips/ AUTO_COMPRESS = FALSE OVERWRITE = FALSE")
        statuses[local.name] = rows[0]["status"] if rows else "UNKNOWN"
    uploaded = sum(status == "UPLOADED" for status in statuses.values())
    log.info("PUT %d documents: %d uploaded, %d already on the stage", len(statuses), uploaded, len(statuses) - uploaded)
    return statuses


# ------------------------------------------------------------------------------------------
# COPY (ingest service)
# ------------------------------------------------------------------------------------------


def copy_sql(target: LoadTarget, paths: Sequence[str]) -> str:
    """The flow's COPY for one bronze table and an explicit list of files (design plan, Part B)."""
    if not paths:
        raise ValueError("COPY needs at least one file")
    files = ", ".join(f"'{check_stage_path(path)}'" for path in paths)
    if target.file_format == "csv":
        return (
            f"COPY INTO {target.qualified_table}\n"
            f"  FROM @{BATCH_STAGE}\n"
            f"  FILES = ({files})\n"
            f"  FILE_FORMAT = (FORMAT_NAME = '{CSV_FORMAT}')\n"
            "  MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE\n"
            "  INCLUDE_METADATA = (_file_name = METADATA$FILENAME, _file_row_number = METADATA$FILE_ROW_NUMBER,\n"
            "                      _file_last_modified = METADATA$FILE_LAST_MODIFIED, _loaded_at = METADATA$START_SCAN_TIME)\n"
            "  ON_ERROR = SKIP_FILE"
        )
    if target.file_format == "json":
        return (
            f"COPY INTO {target.qualified_table} (raw, _file_name, _file_row_number, _file_last_modified, _loaded_at)\n"
            "  FROM (SELECT $1, METADATA$FILENAME, METADATA$FILE_ROW_NUMBER,\n"
            "               METADATA$FILE_LAST_MODIFIED, METADATA$START_SCAN_TIME\n"
            f"        FROM @{BATCH_STAGE})\n"
            f"  FILES = ({files})\n"
            f"  FILE_FORMAT = (FORMAT_NAME = '{JSON_FORMAT}')\n"
            "  ON_ERROR = SKIP_FILE"
        )
    raise ValueError(f"unknown file format {target.file_format!r}")


@dataclass(frozen=True)
class CopyResult:
    """One file's line in COPY's report."""

    file: str
    status: str
    rows_parsed: int | None
    rows_loaded: int | None
    first_error: str | None


def parse_copy_rows(rows: Iterable[dict[str, Any]]) -> dict[str, CopyResult]:
    """COPY's report, keyed by stage path as the manifest writes it."""
    results: dict[str, CopyResult] = {}
    for row in rows:
        if "file" not in row:
            # "Copy executed with 0 files processed." comes as one row with only a status column.
            continue
        path = from_copy_name(row["file"])
        error = row.get("first_error")
        results[path] = CopyResult(
            file=path,
            status=row["status"],
            rows_parsed=row.get("rows_parsed"),
            rows_loaded=row.get("rows_loaded"),
            first_error=without_quoted_text(error.strip())[:FIRST_ERROR_LIMIT] if isinstance(error, str) else None,
        )
    return results


def without_quoted_text(error: str) -> str:
    """COPY's error with everything from its first single quote to its last replaced by '…'.

    COPY quotes the value it couldn't read, as in "Numeric value 'abc' is not recognized". A value
    can hold a quote of its own, as in 'O'Reilly', so the span runs to the last quote, not the next.
    """
    first, last = error.find("'"), error.rfind("'")
    if first == -1:
        return error
    if first == last:
        return error[:first] + "'…"
    return error[:first] + "'…'" + error[last + 1 :]


def copy_files(conn: SnowflakeConnection, target: LoadTarget, paths: Sequence[str]) -> dict[str, CopyResult]:
    return parse_copy_rows(query(conn, copy_sql(target, paths)))


# ------------------------------------------------------------------------------------------
# The load audit
# ------------------------------------------------------------------------------------------

LOADED, REJECTED, TRUNCATED = "LOADED", "REJECTED", "TRUNCATED"
AUDIT_COLUMNS = (
    "file_name",
    "source",
    "entity",
    "business_date",
    "file_version",
    "status",
    "rows_expected",
    "rows_parsed",
    "rows_loaded",
    "first_error",
    "flow_run_id",
)


@dataclass(frozen=True)
class AuditRow:
    file_name: str
    source: str
    entity: str
    business_date: date
    file_version: int
    status: str
    rows_expected: int
    rows_parsed: int | None
    rows_loaded: int | None
    first_error: str | None
    flow_run_id: str | None

    def values(self) -> tuple[Any, ...]:
        return tuple(getattr(self, column) for column in AUDIT_COLUMNS)


def _row(file: delivery.DeliveredFile, source: str, status: str, flow_run_id: str | None, **counts: Any) -> AuditRow:
    return AuditRow(
        file_name=file.stage_path,
        source=source,
        entity=file.entity,
        business_date=file.business_date,
        file_version=file.version,
        status=status,
        rows_expected=file.rows,
        rows_parsed=counts.get("rows_parsed"),
        rows_loaded=counts.get("rows_loaded"),
        first_error=counts.get("first_error"),
        flow_run_id=flow_run_id,
    )


@dataclass(frozen=True)
class AuditPlan:
    """What COPY's report means for each file: rows to write now, and files loaded by an earlier run."""

    rows: tuple[AuditRow, ...]
    loaded_before: tuple[delivery.DeliveredFile, ...]


def plan_audit(
    source: str,
    files: Sequence[delivery.DeliveredFile],
    results: dict[str, CopyResult],
    flow_run_id: str | None = None,
) -> AuditPlan:
    rows: list[AuditRow] = []
    loaded_before: list[delivery.DeliveredFile] = []
    for file in files:
        result = results.get(file.stage_path)
        if result is None:
            raise UnexpectedCopyResult(f"COPY reported nothing for {file.stage_path}")
        if result.status == "LOADED":
            status = LOADED if result.rows_loaded == file.rows else TRUNCATED
            rows.append(
                _row(file, source, status, flow_run_id, rows_parsed=result.rows_parsed, rows_loaded=result.rows_loaded)
            )
        elif result.status == "LOAD_FAILED":
            rows.append(
                _row(
                    file,
                    source,
                    REJECTED,
                    flow_run_id,
                    rows_parsed=result.rows_parsed,
                    rows_loaded=result.rows_loaded or 0,
                    first_error=result.first_error,
                )
            )
        elif result.status == "LOAD_SKIPPED":
            loaded_before.append(file)
        else:
            # PARTIALLY_LOADED can't happen with ON_ERROR = SKIP_FILE.
            raise UnexpectedCopyResult(f"COPY reported {result.status} for {file.stage_path}")
    return AuditPlan(tuple(rows), tuple(loaded_before))


def resolve_loaded_before(
    source: str,
    files: Sequence[delivery.DeliveredFile],
    audited: dict[str, set[str]],
    bronze_rows: dict[str, int],
    flow_run_id: str | None = None,
) -> tuple[list[AuditRow], dict[str, str]]:
    """Audit rows for files COPY skipped as loaded before, and each file's status.

    audited holds each path's statuses already in LOAD_AUDIT; bronze_rows holds each path's row
    count in its bronze table. Only a file with no LOADED or TRUNCATED row gets a new row.
    """
    rows: list[AuditRow] = []
    statuses: dict[str, str] = {}
    for file in files:
        earlier = audited.get(file.stage_path, set())
        if LOADED in earlier:
            statuses[file.stage_path] = LOADED
        elif TRUNCATED in earlier:
            statuses[file.stage_path] = TRUNCATED
        else:
            count = bronze_rows.get(file.stage_path, 0)
            status = LOADED if count == file.rows else TRUNCATED
            rows.append(_row(file, source, status, flow_run_id, rows_loaded=count))
            statuses[file.stage_path] = status
    return rows, statuses


def audit_statuses(conn: SnowflakeConnection, paths: Sequence[str]) -> dict[str, set[str]]:
    """Each path's statuses in LOAD_AUDIT. Read as the transform service."""
    if not paths:
        return {}
    statuses: dict[str, set[str]] = {}
    sql = f"SELECT file_name, status FROM {LOAD_AUDIT} WHERE ARRAY_CONTAINS(file_name::VARIANT, PARSE_JSON(%s))"
    for row in query(conn, sql, (json_list(paths),)):
        statuses.setdefault(row["file_name"], set()).add(row["status"])
    return statuses


def bronze_row_counts(conn: SnowflakeConnection, target: LoadTarget, paths: Sequence[str]) -> dict[str, int]:
    """Each path's row count in its bronze table. Read as the transform service."""
    if not paths:
        return {}
    sql = (
        f"SELECT _file_name, COUNT(*) AS row_count FROM {target.qualified_table} "
        "WHERE ARRAY_CONTAINS(_file_name::VARIANT, PARSE_JSON(%s)) GROUP BY _file_name"
    )
    return {row["_file_name"]: row["row_count"] for row in query(conn, sql, (json_list(paths),))}


def insert_audit(conn: SnowflakeConnection, rows: Sequence[AuditRow]) -> None:
    """Writes the audit rows as the ingest service, with the platform's real time."""
    if not rows:
        return
    placeholders = ", ".join(["%s"] * len(AUDIT_COLUMNS))
    sql = (
        f"INSERT INTO {LOAD_AUDIT} ({', '.join(AUDIT_COLUMNS)}, audited_at) "
        f"VALUES ({placeholders}, CURRENT_TIMESTAMP())"
    )
    with conn.cursor() as cursor:
        cursor.executemany(sql, [row.values() for row in rows])


def copy_and_audit(
    ingest: SnowflakeConnection,
    transform: SnowflakeConnection,
    out_dir: Path,
    manifests: Sequence[delivery.Manifest],
    flow_run_id: str | None = None,
) -> dict[str, str]:
    """PUTs, COPYs and audits every file in the manifests. Returns each path's final status.

    Raises LoadIncomplete unless every file is LOADED. The audit rows are written either way.
    """
    files_by_target: dict[tuple[str, str], list[delivery.DeliveredFile]] = {}
    for manifest in manifests:
        for file in manifest.files:
            key = (manifest.source, file.entity)
            if key not in TARGETS:
                raise ValueError(f"no bronze table for {manifest.source}/{file.entity}")
            files_by_target.setdefault(key, []).append(file)

    all_files = [file for files in files_by_target.values() for file in files]
    put_files(ingest, out_dir, all_files)

    statuses: dict[str, str] = {}
    rows: list[AuditRow] = []
    for (source, entity), files in files_by_target.items():
        target = TARGETS[(source, entity)]
        results = copy_files(ingest, target, [file.stage_path for file in files])
        plan = plan_audit(source, files, results, flow_run_id)
        rows.extend(plan.rows)
        statuses.update({row.file_name: row.status for row in plan.rows})
        if plan.loaded_before:
            paths = [file.stage_path for file in plan.loaded_before]
            audited = audit_statuses(transform, paths)
            needs_count = [path for path in paths if not audited.get(path, set()) & {LOADED, TRUNCATED}]
            counts = bronze_row_counts(transform, target, needs_count)
            late_rows, late_statuses = resolve_loaded_before(source, plan.loaded_before, audited, counts, flow_run_id)
            rows.extend(late_rows)
            statuses.update(late_statuses)

    insert_audit(ingest, rows)
    summary = {status: sum(1 for value in statuses.values() if value == status) for status in sorted(set(statuses.values()))}
    log.info("Loaded %d files: %s; wrote %d audit rows", len(statuses), summary, len(rows))

    not_loaded = {path: status for path, status in statuses.items() if status != LOADED}
    if not_loaded:
        first = sorted(not_loaded)[0]
        raise LoadIncomplete(
            f"{len(not_loaded)} of {len(statuses)} files didn't load in full, such as {first} ({not_loaded[first]}). "
            "LOAD_AUDIT has the details. A corrected file loads as a new version.",
            statuses,
        )
    return statuses


# ------------------------------------------------------------------------------------------
# Reads for the generators (transform service)
# ------------------------------------------------------------------------------------------


def demo_today(conn: SnowflakeConnection) -> date:
    """The demo's today: the listing's latest SPY close, from the one view that defines it (Decision 1)."""
    rows = query(conn, f"SELECT demo_today FROM {DATABASE}.SILVER.DEMO_TODAY")
    if not rows or rows[0]["demo_today"] is None:
        raise RuntimeError("SILVER.DEMO_TODAY is empty. Run dbt to build it (first_run does).")
    return rows[0]["demo_today"]


def loaded_market_dates(conn: SnowflakeConnection, first_day: date, last_day: date) -> set[date]:
    """Business dates from first_day to last_day whose prices file has a LOADED audit row."""
    sql = (
        f"SELECT DISTINCT business_date FROM {LOAD_AUDIT} "
        "WHERE source = 'yahoo' AND entity = 'prices' AND status = 'LOADED' AND business_date BETWEEN %s AND %s"
    )
    return {row["business_date"] for row in query(conn, sql, (first_day, last_day))}


def complete_dates(conn: SnowflakeConnection, source: str, first_day: date, last_day: date) -> dict[date, set[str]]:
    """Each business date's LOADED paths for a source. The flow compares them with its manifests."""
    sql = (
        f"SELECT business_date, file_name FROM {LOAD_AUDIT} "
        "WHERE source = %s AND status = 'LOADED' AND business_date BETWEEN %s AND %s"
    )
    loaded: dict[date, set[str]] = {}
    for row in query(conn, sql, (source, first_day, last_day)):
        loaded.setdefault(row["business_date"], set()).add(row["file_name"])
    return loaded
