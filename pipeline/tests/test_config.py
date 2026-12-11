"""Settings: defaults, the .env file and the environment."""

from datetime import date
from pathlib import Path

import pytest

from wealth_pipeline.config import PIPELINE_DIR, Settings

SETTING_NAMES = [
    "SNOWFLAKE_ACCOUNT",
    "SVC_INGEST_KEY",
    "SVC_TRANSFORM_KEY",
    "MARKETPLACE_DB",
    "HISTORY_START",
    "HISTORY_TRADING_DAYS",
    "WORLD_SEED",
    "HOLIDAYS_FILE",
    "UNIVERSE_FILE",
    "FEE_SCHEDULE_FILE",
    "DBT_DIR",
    "OUT_DIR",
    "NOTES_MODEL",
]


@pytest.fixture(autouse=True)
def clean_environment(monkeypatch):
    for name in SETTING_NAMES:
        monkeypatch.delenv(name, raising=False)


def test_defaults_work_without_a_env_file():
    settings = Settings(_env_file=None)
    assert settings.holidays_file.is_file()
    assert settings.out_dir == PIPELINE_DIR / "out"
    assert (settings.history_start, settings.history_trading_days) == (date(2026, 3, 9), 126)
    assert settings.snowflake_account is None


def test_key_paths_expand_the_home_folder():
    settings = Settings(_env_file=None)
    assert settings.svc_ingest_key == Path.home() / ".snowflake" / "keys" / "svc_ingest.p8"


def test_the_env_file_is_read(tmp_path):
    env_file = tmp_path / ".env"
    env_file.write_text("SNOWFLAKE_ACCOUNT=myorg-myaccount\nWORLD_SEED=42\n", encoding="utf-8")
    settings = Settings(_env_file=env_file)
    assert (settings.snowflake_account, settings.world_seed) == ("myorg-myaccount", 42)


def test_the_environment_overrides_the_env_file(tmp_path, monkeypatch):
    env_file = tmp_path / ".env"
    env_file.write_text("WORLD_SEED=42\n", encoding="utf-8")
    monkeypatch.setenv("WORLD_SEED", "7")
    assert Settings(_env_file=env_file).world_seed == 7


def test_the_env_example_lists_only_real_settings():
    lines = (PIPELINE_DIR / ".env.example").read_text(encoding="utf-8").splitlines()
    names = {line.split("=", 1)[0] for line in lines if line and not line.startswith("#")}
    assert set(SETTING_NAMES) == {name.upper() for name in Settings.model_fields}
    assert names <= set(SETTING_NAMES)


def test_the_env_example_loads_with_unset_optional_fields():
    settings = Settings(_env_file=PIPELINE_DIR / ".env.example")
    assert settings.snowflake_account is None
    assert settings.marketplace_db is None
    assert (settings.history_start, settings.history_trading_days) == (date(2026, 3, 9), 126)
    assert settings.world_seed == 20261207


def test_blank_optional_strings_normalize_to_none(monkeypatch):
    monkeypatch.setenv("SNOWFLAKE_ACCOUNT", "   ")
    monkeypatch.setenv("MARKETPLACE_DB", "")
    settings = Settings(_env_file=None)
    assert settings.snowflake_account is None
    assert settings.marketplace_db is None


def test_blank_path_is_rejected(monkeypatch):
    monkeypatch.setenv("SVC_INGEST_KEY", "   ")
    with pytest.raises(ValueError, match="path cannot be empty"):
        Settings(_env_file=None)


def test_env_path_expands_home(monkeypatch):
    monkeypatch.setenv("SVC_INGEST_KEY", "~/custom/ingest.p8")
    settings = Settings(_env_file=None)
    assert settings.svc_ingest_key == Path.home() / "custom" / "ingest.p8"


@pytest.mark.parametrize("days", ["0", "-1"])
def test_a_window_must_hold_at_least_one_day(monkeypatch, days):
    monkeypatch.setenv("HISTORY_TRADING_DAYS", days)
    with pytest.raises(ValueError):
        Settings(_env_file=None)


def test_invalid_history_start_is_rejected(monkeypatch):
    monkeypatch.setenv("HISTORY_START", "not-a-date")
    with pytest.raises(ValueError):
        Settings(_env_file=None)
