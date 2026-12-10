"""Shared fixtures. No test reaches the network: yfinance's download is blocked for every test."""

import pytest
import yfinance

from wealth_pipeline.config import Settings
from wealth_pipeline.trading_calendar import TradingCalendar


def _no_network(*args, **kwargs):
    raise AssertionError("a test called yfinance.download; pass a stub instead")


@pytest.fixture(autouse=True)
def _block_yahoo(monkeypatch):
    monkeypatch.setattr(yfinance, "download", _no_network)


@pytest.fixture(scope="session")
def calendar():
    return TradingCalendar.from_file(Settings(_env_file=None).holidays_file)
