"""Generates the synthetic sources' files, one business date at a time (build plan, steps 9 and 10).

The generator holds the replay in memory: the ledger, the CRM's history and each pattern's
transactions so far. It advances one trading day at a time from the first history date, so
catch_up can write a run of dates in one pass, and writing one date means replaying the dates
before it first. Writing a date twice gives byte-identical files.

Each date gets three manifests, written after their files:

- custodian: accounts, positions and transactions. The day after the restated date also
  carries positions v2 for that date (Decision 2).
- crm: clients, households, advisors and branches. Notes get their own manifest (step 14).
- compliance: flags and flag transactions, usually header-only.
"""

from __future__ import annotations

from collections import defaultdict, deque
from collections.abc import Sequence
from datetime import date
from pathlib import Path

from wealth_pipeline import delivery, planted
from wealth_pipeline.fees import FeeSchedule
from wealth_pipeline.sim.crm_changes import Change, CrmHistory
from wealth_pipeline.sim.ledger import DayResult, Ledger, LedgerState, Market, PositionRow, Txn
from wealth_pipeline.sim.patterns import PatternPlan, plan_patterns
from wealth_pipeline.trading_calendar import TradingCalendar
from wealth_pipeline.world.model import World
from wealth_pipeline.writers import crm, custodian, flags

SOURCES = (custodian.SOURCE, crm.SOURCE, flags.SOURCE)
RECENT_DAYS = 10  # how many days of results and CRM changes the notes' prompts look back over


def expected_paths(day: date, calendar: TradingCalendar) -> list[str]:
    """Every synthetic file a date's manifests list, notes aside. catch_up compares them with the audit."""
    paths = [delivery.stage_path(custodian.SOURCE, entity, day, 1, "csv.gz") for entity in ("accounts", "positions", "transactions")]
    paths += [delivery.stage_path(crm.SOURCE, entity, day, 1, "json.gz") for entity in crm.ENTITIES]
    paths += [delivery.stage_path(flags.SOURCE, entity, day, 1, "csv.gz") for entity in ("flags", "flag_transactions")]
    if day == calendar.next_trading_day(planted.RESTATED_DATE):
        paths.append(delivery.stage_path(custodian.SOURCE, "positions", planted.RESTATED_DATE, 2, "csv.gz"))
    return sorted(paths)


class Generator:
    def __init__(
        self,
        world: World,
        market: Market,
        calendar: TradingCalendar,
        fees: FeeSchedule,
        history_days: Sequence[date],
    ) -> None:
        self.world = world
        self.calendar = calendar
        self.plan: PatternPlan = plan_patterns(world, history_days)
        self.ledger = Ledger(world, market, calendar, fees, self.plan.schedule)
        self.crm = CrmHistory(world, history_days)
        self.state: LedgerState | None = None
        self.result: DayResult | None = None
        self.changes: list[Change] | None = None
        self.pattern_transactions: dict[str, list[Txn]] = defaultdict(list)
        self.restated: tuple[list[PositionRow], tuple[tuple[str, str], ...]] | None = None
        # The last few days' results and CRM changes, for the notes' recent events.
        self.recent: deque[tuple[DayResult, list[Change]]] = deque(maxlen=RECENT_DAYS)

    @property
    def day(self) -> date | None:
        return self.state.day if self.state else None

    def advance(self, day: date) -> None:
        """Replays one more day: the first history date, or the trading day after the last."""
        if self.state is None:
            if day != self.world.first_day:
                raise ValueError(f"the replay starts at {self.world.first_day}, not {day}")
            self.state = self.ledger.start()
            self.result, self.changes = None, None
        else:
            self.result = self.ledger.step(self.state, day)
            self.changes = self.crm.advance(day)
            for txn in self.result.transactions:
                if txn.pattern:
                    self.pattern_transactions[txn.pattern].append(txn)
            self.recent.append((self.result, self.changes))
        if day == planted.RESTATED_DATE:
            closed = self.result.closed_positions if self.result else ()
            self.restated = (self.ledger.positions(self.state), closed)

    def advance_to(self, day: date) -> None:
        """Replays every day through day."""
        if self.state is None:
            self.advance(self.world.first_day)
        while self.state.day < day:
            self.advance(self.calendar.next_trading_day(self.state.day))
        if self.state.day != day:
            raise ValueError(f"the replay is past {day}, at {self.state.day}")

    def positions(self) -> list[PositionRow]:
        return self.ledger.positions(self.state)

    # -- writing ---------------------------------------------------------------------------------

    def write(self, out_dir: Path) -> list[delivery.Manifest]:
        """Writes the current day's files, then their manifests."""
        if self.state is None:
            raise ValueError("advance the generator to a date before writing it")
        day = self.state.day
        manifests = [
            delivery.Manifest(custodian.SOURCE, day, tuple(self._custodian_files(out_dir, day))),
            delivery.Manifest(crm.SOURCE, day, tuple(self._crm_files(out_dir, day))),
            delivery.Manifest(flags.SOURCE, day, tuple(self._flag_files(out_dir, day))),
        ]
        for manifest in manifests:
            delivery.write_manifest(out_dir, manifest)
        return manifests

    def _csv(self, out_dir: Path, source: str, entity: str, day: date, header: list[str], rows: list[list[str]], version: int = 1):
        path = delivery.stage_path(source, entity, day, version, "csv.gz")
        delivery.write_atomic(out_dir / path, delivery.csv_gz_bytes(header, rows))
        return delivery.DeliveredFile(path, entity, day, version, len(rows))

    def _json(self, out_dir: Path, source: str, entity: str, day: date, records: list[dict]):
        path = delivery.stage_path(source, entity, day, 1, "json.gz")
        delivery.write_atomic(out_dir / path, delivery.jsonl_gz_bytes(records))
        return delivery.DeliveredFile(path, entity, day, 1, len(records))

    def _custodian_files(self, out_dir: Path, day: date) -> list[delivery.DeliveredFile]:
        seed = self.world.seed
        positions = self.positions()
        closed = self.result.closed_positions if self.result else ()
        wrong = None
        if day == planted.RESTATED_DATE:
            wrong = planted.restated_position(seed, [(p.account_number, p.ticker) for p in positions])
        transactions = self.result.transactions if self.result else ()
        files = [
            self._csv(out_dir, custodian.SOURCE, "accounts", day, custodian.ACCOUNTS_HEADER, custodian.account_rows(self.world, day, self.result)),
            self._csv(out_dir, custodian.SOURCE, "positions", day, custodian.POSITIONS_HEADER, custodian.position_rows(day, positions, closed, wrong)),
            self._csv(out_dir, custodian.SOURCE, "transactions", day, custodian.TRANSACTIONS_HEADER, custodian.transaction_rows(self.world, transactions)),
        ]  # fmt: skip
        if self.restated is not None and day == self.calendar.next_trading_day(planted.RESTATED_DATE):
            restated_positions, restated_closed = self.restated
            rows = custodian.position_rows(planted.RESTATED_DATE, restated_positions, restated_closed)
            files.append(self._csv(out_dir, custodian.SOURCE, "positions", planted.RESTATED_DATE, custodian.POSITIONS_HEADER, rows, 2))
        return files

    def _crm_files(self, out_dir: Path, day: date) -> list[delivery.DeliveredFile]:
        by_entity = crm.records(self.world, day, self.changes, self.crm.households)
        return [self._json(out_dir, crm.SOURCE, entity, day, by_entity[entity]) for entity in crm.ENTITIES]

    def _flag_files(self, out_dir: Path, day: date) -> list[delivery.DeliveredFile]:
        flag_rows, link_rows = flags.rows(self.world.seed, day, self.plan, self.pattern_transactions)
        return [
            self._csv(out_dir, flags.SOURCE, "flags", day, flags.FLAGS_HEADER, flag_rows),
            self._csv(out_dir, flags.SOURCE, "flag_transactions", day, flags.LINKS_HEADER, link_rows),
        ]
