"""Settings, read from pipeline/.env and then the environment.

Every setting has a working default except the account, the Marketplace database and the notes
model. The steps that need them check for them (build plan, steps 3, 5 and 14).
"""

from datetime import date
from pathlib import Path

from pydantic import Field, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

PIPELINE_DIR = Path(__file__).resolve().parents[2]
REPO_DIR = PIPELINE_DIR.parent


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=PIPELINE_DIR / ".env",
        extra="ignore",
        validate_default=True,
    )

    snowflake_account: str | None = None
    svc_ingest_key: Path = Path("~/.snowflake/keys/svc_ingest.p8")
    svc_transform_key: Path = Path("~/.snowflake/keys/svc_transform.p8")
    marketplace_db: str | None = None

    # 126 trading days, 2026-03-09 to 2026-09-04. The demo's today follows the Marketplace
    # listing, about three months behind the real calendar (design plan, Decision 1).
    history_start: date = date(2026, 3, 9)
    history_trading_days: int = Field(default=126, gt=0)
    world_seed: int = 20261207

    holidays_file: Path = REPO_DIR / "dbt" / "seeds" / "market_holidays.csv"
    universe_file: Path = REPO_DIR / "dbt" / "seeds" / "universe.csv"
    fee_schedule_file: Path = REPO_DIR / "dbt" / "seeds" / "fee_schedule.csv"
    dbt_dir: Path = REPO_DIR / "dbt"
    out_dir: Path = PIPELINE_DIR / "out"

    # The model that writes notes, emails and call transcripts: claude-sonnet-4-5 (build step 14).
    # Until it's set, those steps write nothing and make no AI calls.
    notes_model: str | None = None

    @field_validator("snowflake_account", "marketplace_db", "notes_model", mode="before")
    @classmethod
    def _empty_str_to_none(cls, value: object) -> object:
        if isinstance(value, str):
            stripped = value.strip()
            return stripped or None
        return value

    @field_validator(
        "svc_ingest_key", "svc_transform_key", "holidays_file", "universe_file", "fee_schedule_file", "dbt_dir", "out_dir",
        mode="before",
    )
    @classmethod
    def _reject_empty_path(cls, value: object) -> object:
        if isinstance(value, str) and not value.strip():
            raise ValueError("path cannot be empty")
        return value

    @field_validator(
        "svc_ingest_key", "svc_transform_key", "holidays_file", "universe_file", "fee_schedule_file", "dbt_dir", "out_dir"
    )
    @classmethod
    def _expand_home(cls, path: Path) -> Path:
        return path.expanduser()
