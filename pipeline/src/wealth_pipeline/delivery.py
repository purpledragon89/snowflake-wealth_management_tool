"""How every source writes its files: named by date and version, gzipped, byte-identical, with a manifest.

A file's path under pipeline/out/ is the path it gets on the batch stage, such as
yahoo/prices/2026-12-07/prices_2026-12-07_v1.csv.gz. A date's manifest is written last,
after all of its files, so a run that stops partway leaves no manifest. A date with no
manifest counts as not written, and the next run writes it again.
"""

from __future__ import annotations

import csv
import gzip
import io
import json
import os
import tempfile
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from datetime import date
from pathlib import Path


@dataclass(frozen=True)
class DeliveredFile:
    stage_path: str
    entity: str
    business_date: date
    version: int
    rows: int


@dataclass(frozen=True)
class Manifest:
    """The files written for one source and date, with each file's row count for the load audit.

    part names a second manifest for the same source and date, written on its own schedule:
    the notes, which a model writes after the day's other CRM files (build plan, step 14).
    """

    source: str
    business_date: date
    files: tuple[DeliveredFile, ...]
    part: str | None = None


def stage_path(source: str, entity: str, business_date: date, version: int, extension: str) -> str:
    day = business_date.isoformat()
    return f"{source}/{entity}/{day}/{entity}_{day}_v{version}.{extension}"


def csv_gz_bytes(header: Sequence[str], rows: Iterable[Sequence[str]]) -> bytes:
    """A gzipped CSV with \\n line endings and a fixed gzip header, so the same rows give the same bytes."""
    buffer = io.StringIO()
    writer = csv.writer(buffer, lineterminator="\n")
    writer.writerow(header)
    writer.writerows(rows)
    return gzip.compress(buffer.getvalue().encode("utf-8"), mtime=0)


def jsonl_gz_bytes(records: Iterable[dict]) -> bytes:
    """Gzipped JSON lines: one record per line, keys in the order given, \n endings, a fixed gzip header."""
    text = "".join(json.dumps(record, separators=(",", ":"), ensure_ascii=False) + "\n" for record in records)
    return gzip.compress(text.encode("utf-8"), mtime=0)


def write_atomic(path: Path, data: bytes) -> None:
    """Writes to a temporary file beside path, then renames it, so path is never half-written."""
    path.parent.mkdir(parents=True, exist_ok=True)
    handle, temporary = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(handle, "wb") as file:
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
        os.replace(temporary, path)
    except BaseException:
        Path(temporary).unlink(missing_ok=True)
        raise


def manifest_path(out_dir: Path, source: str, business_date: date, part: str | None = None) -> Path:
    suffix = f"_{part}" if part else ""
    return out_dir / "manifests" / source / f"{business_date.isoformat()}{suffix}.json"


def write_manifest(out_dir: Path, manifest: Manifest) -> Path:
    body = {
        "source": manifest.source,
        "business_date": manifest.business_date.isoformat(),
        "files": [
            {
                "stage_path": file.stage_path,
                "entity": file.entity,
                "business_date": file.business_date.isoformat(),
                "version": file.version,
                "rows": file.rows,
            }
            for file in manifest.files
        ],
    }
    if manifest.part:
        body["part"] = manifest.part
    path = manifest_path(out_dir, manifest.source, manifest.business_date, manifest.part)
    write_atomic(path, (json.dumps(body, indent=2) + "\n").encode("utf-8"))
    return path


def read_manifest(out_dir: Path, source: str, business_date: date, part: str | None = None) -> Manifest | None:
    """The date's manifest, or None if it hasn't been written."""
    path = manifest_path(out_dir, source, business_date, part)
    if not path.exists():
        return None
    body = json.loads(path.read_text(encoding="utf-8"))
    files = tuple(
        DeliveredFile(
            stage_path=file["stage_path"],
            entity=file["entity"],
            business_date=date.fromisoformat(file["business_date"]),
            version=file["version"],
            rows=file["rows"],
        )
        for file in body["files"]
    )
    return Manifest(body["source"], date.fromisoformat(body["business_date"]), files, body.get("part"))


def is_written(out_dir: Path, source: str, business_date: date, part: str | None = None) -> bool:
    """True if the date's manifest and every file it lists are in out_dir."""
    manifest = read_manifest(out_dir, source, business_date, part)
    if manifest is None:
        return False
    return all((out_dir / file.stage_path).is_file() for file in manifest.files)
