"""The ips_documents flow: the investment policy statements, to LANDING.DOCS_STAGE (build plan, step 13).

The PDFs are written locally first, then uploaded as the ingest service without overwriting, so a
rerun uploads nothing new. AI_PARSE_DOCUMENT and AI_EXTRACT read them in step 3.
"""

from __future__ import annotations

import logging

from prefect import flow, task

from wealth_pipeline import snowflake_io
from wealth_pipeline.config import Settings
from wealth_pipeline.flows.daily import NO_RESULTS
from wealth_pipeline.world import load_world
from wealth_pipeline.writers import ips_pdf

log = logging.getLogger(__name__)


def write_and_upload(settings: Settings) -> dict[str, str]:
    paths = ips_pdf.write(load_world(settings), settings.out_dir)
    ingest = snowflake_io.connect(settings, snowflake_io.Service.INGEST)
    try:
        return snowflake_io.put_documents(ingest, paths)
    finally:
        ingest.close()


@task(**NO_RESULTS)
def upload_statements(settings: Settings) -> int:
    statuses = write_and_upload(settings)
    return sum(status == "UPLOADED" for status in statuses.values())


@flow(name="ips_documents")
def ips_documents() -> int:
    """Writes the 27 statements and uploads any the stage doesn't have. Returns how many it uploaded."""
    uploaded = upload_statements(Settings())
    log.info("ips_documents: %d uploaded", uploaded)
    return uploaded
