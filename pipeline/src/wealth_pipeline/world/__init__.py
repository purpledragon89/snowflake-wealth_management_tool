"""The firm and its clients, generated once from WORLD_SEED (build plan, step 7)."""

from __future__ import annotations

from wealth_pipeline import universe
from wealth_pipeline.config import Settings
from wealth_pipeline.fees import FeeSchedule
from wealth_pipeline.trading_calendar import TradingCalendar
from wealth_pipeline.world.build import build_world
from wealth_pipeline.world.model import World

__all__ = ["World", "build_world", "load_world"]


def load_world(settings: Settings, calendar: TradingCalendar | None = None) -> World:
    """The world for the settings' seed, universe, history and fee schedule."""
    calendar = calendar or TradingCalendar.from_file(settings.holidays_file)
    days = calendar.window(settings.history_start, settings.history_trading_days)
    return build_world(
        settings.world_seed,
        universe.read_universe(settings.universe_file),
        days,
        FeeSchedule.from_file(settings.fee_schedule_file),
    )
