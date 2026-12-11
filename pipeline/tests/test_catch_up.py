"""catch_up runs by hand and ends with the build; nothing is scheduled (build plan, step 12).

The flow's tasks, the batch and the lock are stubbed, so no Snowflake, Yahoo or Prefect server is
needed: the flows' undecorated functions are called directly.
"""

from contextlib import nullcontext
from datetime import date

from wealth_pipeline import serve
from wealth_pipeline.flows import daily


class FakeBatch:
    def __init__(self, pending):
        self.pending = pending

    def demo_today(self):
        return date(2026, 9, 9)

    def pending_dates(self, through):
        return [d for d in self.pending if d <= through]


def stub(monkeypatch, pending, closes=lambda day: True):
    calls = {"run": [], "build": []}
    monkeypatch.setattr(daily.batch_module, "open_batch", lambda *a: FakeBatch(pending))
    monkeypatch.setattr(daily.batch_module, "close_batch", lambda batch: None)
    monkeypatch.setattr(daily, "batch_lock", lambda *a: nullcontext())
    monkeypatch.setattr(daily, "_flow_run_id", lambda: None)
    monkeypatch.setattr(daily, "Settings", lambda: "settings")
    monkeypatch.setattr(daily, "run_date", lambda batch, day: calls["run"].append(day) or closes(day))
    monkeypatch.setattr(daily, "build_warehouse", lambda settings, through: calls["build"].append(through))
    return calls


def test_catch_up_loads_each_pending_date_then_builds_once(monkeypatch):
    calls = stub(monkeypatch, [date(2026, 9, 8), date(2026, 9, 9)])
    assert daily.catch_up.fn() == ["2026-09-08", "2026-09-09"]
    assert calls["run"] == [date(2026, 9, 8), date(2026, 9, 9)]
    assert calls["build"] == [date(2026, 9, 9)]


def test_catch_up_builds_even_with_nothing_pending(monkeypatch):
    calls = stub(monkeypatch, [])
    assert daily.catch_up.fn() == []
    assert calls["build"] == [date(2026, 9, 9)]


def test_catch_up_stops_at_a_day_not_closed_and_still_builds_what_loaded(monkeypatch):
    calls = stub(monkeypatch, [date(2026, 9, 8), date(2026, 9, 9)], closes=lambda day: day < date(2026, 9, 9))
    assert daily.catch_up.fn() == ["2026-09-08"]
    assert calls["build"] == [date(2026, 9, 9)]


def test_catch_up_without_build_only_loads(monkeypatch):
    calls = stub(monkeypatch, [date(2026, 9, 8)])
    assert daily.catch_up.fn(build=False) == ["2026-09-08"]
    assert calls["build"] == []


def test_daily_batch_builds_only_a_date_that_closed(monkeypatch):
    calls = stub(monkeypatch, [], closes=lambda day: False)
    assert daily.daily_batch.fn(date(2026, 9, 8)) == "2026-09-08: not closed yet"
    assert calls["build"] == []
    calls = stub(monkeypatch, [])
    assert daily.daily_batch.fn(date(2026, 9, 8)) == "2026-09-08: done"
    assert calls["build"] == [date(2026, 9, 8)]


def test_nothing_is_scheduled(monkeypatch):
    served = []
    monkeypatch.setattr(serve, "ensure_batch_limit", lambda: None)
    monkeypatch.setattr(serve, "serve", lambda *deployments: served.extend(deployments))
    serve.main()
    assert {d.name for d in served} == {"catch_up", "daily_batch", "first_run", "ips_documents"}
    assert all(not d.schedules for d in served)


def test_the_command_line_has_catch_up():
    from wealth_pipeline.cli import build_parser

    args = build_parser().parse_args(["catch-up", "--through", "2026-09-09", "--no-build"])
    assert args.through == date(2026, 9, 9) and args.no_build
