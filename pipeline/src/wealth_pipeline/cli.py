"""The pipeline's command line: `uv run wealth <command>` from pipeline/.

Each command is one piece of the daily flow, runnable by hand. Prefect runs the same functions
(build plan, step 11). Each command's help says whether it touches Snowflake, Yahoo or the AI
functions; the local ones need neither.

The commands that write to Snowflake (load-market, run-dates, notes and calls) take the
wealth-batch slot the served flows hold while they write, so they need the Prefect server
running, and they stop with exit code 3 if it isn't, or if a flow holds the slot (batch_lock.py).
"""

from __future__ import annotations

import argparse
import functools
import json
import logging
import sys
from collections import Counter
from collections.abc import Callable, Sequence
from datetime import date

from wealth_pipeline import batch as batch_module
from wealth_pipeline import check_market, delivery, market, market_load, snowflake_io, universe
from wealth_pipeline.config import Settings


def _date(text: str) -> date:
    try:
        return date.fromisoformat(text)
    except ValueError as error:
        raise argparse.ArgumentTypeError(f"{text!r} isn't a date like 2026-03-09") from error


def _range(settings: Settings, args: argparse.Namespace) -> tuple[date, date]:
    days = market_load.history_days(settings)
    return args.start or days[0], args.end or days[-1]


Command = Callable[[Settings, argparse.Namespace], int]


def _locked(command: Command) -> Command:
    """A command that writes to Snowflake, run inside the wealth-batch slot (batch_lock.py)."""

    @functools.wraps(command)
    def run(settings: Settings, args: argparse.Namespace) -> int:
        from wealth_pipeline.batch_lock import BatchBusy, PrefectServerUnavailable, command_lock

        try:
            with command_lock():
                return command(settings, args)
        except (PrefectServerUnavailable, BatchBusy) as error:
            print(error, file=sys.stderr)
            return 3

    return run


# -- market data (step 5) ------------------------------------------------------------------------


def cmd_fetch_market(settings: Settings, args: argparse.Namespace) -> int:
    first, last = _range(settings, args)
    ingest = None if args.local_only else snowflake_io.connect(settings, snowflake_io.Service.INGEST)
    try:
        result = market_load.fetcher(settings, ingest=ingest).fetch(first, last)
    except market.MarketDataNotReady as error:
        print(f"Not ready: {error}", file=sys.stderr)
        return 2
    finally:
        if ingest is not None:
            ingest.close()
    print(f"{result.status.value}: fetched {len(result.fetched)} dates, {len(result.already_delivered)} already delivered")
    if result.ready_at:
        print(f"Ready at {result.ready_at.isoformat()}")
    return 0


def cmd_check_market(settings: Settings, args: argparse.Namespace) -> int:
    first, last = _range(settings, args)
    days = market_load.calendar(settings).trading_days(first, last)
    report = check_market.check(settings.out_dir, days, universe.tickers(settings.universe_file))
    print("\n".join(report.lines))
    print(f"\n{report.failed} checks failed." if report.failed else "\nEvery check passed. Check the CHECK BY HAND lines.")
    return 1 if report.failed else 0


def cmd_load_market(settings: Settings, args: argparse.Namespace) -> int:
    first, last = _range(settings, args)
    days = market_load.calendar(settings).trading_days(first, last)
    ingest = snowflake_io.connect(settings, snowflake_io.Service.INGEST)
    transform = snowflake_io.connect(settings, snowflake_io.Service.TRANSFORM)
    try:
        statuses = market_load.load(settings, ingest, transform, days)
    except snowflake_io.LoadIncomplete as error:
        print(f"Load incomplete: {error}", file=sys.stderr)
        return 1
    finally:
        ingest.close()
        transform.close()
    print(f"Loaded all {len(statuses)} files for {len(days)} dates.")
    return 0


# -- the world and the replay (steps 7 and 8) ----------------------------------------------------


def cmd_world(settings: Settings, args: argparse.Namespace) -> int:
    from wealth_pipeline.world import load_world
    from wealth_pipeline.writers import mappings

    world = load_world(settings)
    counts = mappings.write(world, settings.out_dir)
    print(f"World: {len(world.households)} households, {len(world.clients)} clients, {len(world.accounts)} accounts.")
    for name, rows in counts.items():
        print(f"  {settings.out_dir / mappings.FOLDER / name}: {rows} rows")
    print("Load them as SECURITYADMIN with: snowflake/run_step2.sh --mappings")
    return 0


def cmd_replay_check(settings: Settings, args: argparse.Namespace) -> int:
    """Replays the history on the recorded closes and prints totals. Read-only, as the transform service."""
    from wealth_pipeline.fees import FeeSchedule
    from wealth_pipeline.generate import Generator
    from wealth_pipeline.sim.ledger import read_market
    from wealth_pipeline.world import load_world

    calendar = market_load.calendar(settings)
    days = market_load.history_days(settings, calendar)
    through = args.through or days[-1]
    transform = snowflake_io.connect(settings, snowflake_io.Service.TRANSFORM)
    try:
        market_data = read_market(transform, days[0], through)
    finally:
        transform.close()
    generator = Generator(
        load_world(settings, calendar), market_data, calendar, FeeSchedule.from_file(settings.fee_schedule_file), days
    )
    counts: Counter[str] = Counter()
    generator.advance(days[0])
    start_value = sum(p.market_value for p in generator.positions())
    while generator.day < through:
        generator.advance(calendar.next_trading_day(generator.day))
        counts.update(t.type for t in generator.result.transactions)
    positions = generator.positions()
    print(f"Replayed {days[0]} to {through}: {len(market_data.actions)} action rows, {len(market_data.closes)} days of closes.")
    print(f"Assets: {start_value:,.2f} on {days[0]}, {sum(p.market_value for p in positions):,.2f} on {through}.")
    print(f"Positions on {through}: {len(positions)} rows.")
    print("Transactions: " + ", ".join(f"{k} {v:,}" for k, v in sorted(counts.items())) + f"; {sum(counts.values()):,} in all.")
    return 0


# -- the batch, by hand (step 11) ----------------------------------------------------------------


def cmd_run_dates(settings: Settings, args: argparse.Namespace) -> int:
    """Runs each trading day from start to end through the whole daily flow, outside a served flow."""
    batch = batch_module.open_batch(settings)
    try:
        for day in batch.calendar.trading_days(args.start, args.end or args.start):
            if batch.fetch_market(day).status is market.FetchStatus.NOT_CLOSED_YET:
                print(f"{day} hasn't closed yet. Stopping.")
                return 2
            batch.load_market([day])
            batch.record_closes(day)
            batch.replay(day)
            manifests = batch.write_files(day)
            if args.notes:
                from wealth_pipeline.writers import calls, notes

                for writer in (notes, calls):
                    manifest = writer.write_for_date(batch, day)
                    manifests += [manifest] if manifest else []
            statuses = batch.load_files(manifests)
            print(f"{day}: {len(statuses)} files LOADED")
    except (snowflake_io.LoadIncomplete, market.MarketDataNotReady) as error:
        print(f"Stopped: {error}", file=sys.stderr)
        return 1
    finally:
        batch_module.close_batch(batch)
    return 0


def cmd_pending(settings: Settings, args: argparse.Namespace) -> int:
    """Lists the dates catch_up would run. Read-only, as the transform service."""
    batch = batch_module.open_batch(settings)
    try:
        through = args.through or batch.demo_today()
        pending = batch.pending_dates(through)
    finally:
        batch_module.close_batch(batch)
    print(f"{len(pending)} dates to run through {through}" + (f", from {pending[0]} to {pending[-1]}." if pending else "."))
    return 0


# -- documents and notes (steps 13 and 14) -------------------------------------------------------


def cmd_ips(settings: Settings, args: argparse.Namespace) -> int:
    from wealth_pipeline.world import load_world
    from wealth_pipeline.writers import ips_pdf

    if args.upload:
        from wealth_pipeline.flows.documents import write_and_upload

        statuses = write_and_upload(settings)
        print(f"Uploaded {sum(s == 'UPLOADED' for s in statuses.values())} of {len(statuses)} statements; the rest were on the stage.")
        return 0
    paths = ips_pdf.write(load_world(settings), settings.out_dir)
    print(f"Wrote {len(paths)} statements to {settings.out_dir / ips_pdf.FOLDER}. Add --upload to send them to the docs stage.")
    return 0


def cmd_notes_sample(settings: Settings, args: argparse.Namespace) -> int:
    """Three notes per candidate model for one date, saved locally to compare. Calls AI_COMPLETE."""
    from wealth_pipeline.writers import notes

    batch = batch_module.open_batch(settings)
    try:
        day = args.date or batch.history_days[60]
        batch.replay(day)
        generator = batch.generator()
        plans = notes.plan_notes(generator.world, batch.calendar, batch.history_days[-1], day)
        chosen = sorted(plans, key=lambda p: (p.pii_kind is None, p.channel))[: args.count]
        prompts = {
            p.note_id: notes.prompt(
                generator.world, p, notes.recent_events(generator, p.household_id), notes.household_assets(generator, p.household_id)
            )
            for p in chosen
        }
        folder = settings.out_dir / "notes_samples"
        for model in args.models.split(","):
            fields, tokens = notes.complete(batch.transform, model.strip(), prompts)
            records = [notes.record(generator.world, p, fields[p.note_id])[0] for p in chosen]
            path = folder / f"{model.strip()}_{day}.json"
            delivery.write_atomic(path, (json.dumps(records, indent=2) + "\n").encode("utf-8"))
            print(f"{model}: {len(records)} notes, {tokens:,} tokens, in {path}")
    finally:
        batch_module.close_batch(batch)
    return 0


def _write_with_model(
    settings: Settings,
    args: argparse.Namespace,
    write_for_date: Callable[[batch_module.Batch, date], delivery.Manifest | None],
    what: str,
    limit: int | None,
) -> int:
    """Writes and loads one AI-written entity for each date from start to end, stopping after limit records."""
    if not settings.notes_model:
        print("NOTES_MODEL is empty. Set it in pipeline/.env, to claude-sonnet-4-5.", file=sys.stderr)
        return 1
    first, last = _range(settings, args)
    batch = batch_module.open_batch(settings)
    written = 0
    try:
        for day in batch.calendar.trading_days(first, last):
            batch.replay(day)
            manifest = write_for_date(batch, day)
            if manifest is None:
                continue
            batch.load_files([manifest])
            written += manifest.files[0].rows
            print(f"{day}: {manifest.files[0].rows} {what}")
            if limit and written >= limit:
                print(f"Stopped after {written} {what}, at {day}.")
                break
    finally:
        batch_module.close_batch(batch)
    return 0


def cmd_notes(settings: Settings, args: argparse.Namespace) -> int:
    """Writes and loads notes and emails for each date, stopping after max-notes. Calls AI_COMPLETE."""
    from wealth_pipeline.writers import notes

    return _write_with_model(settings, args, notes.write_for_date, "notes", args.max_notes)


def cmd_calls(settings: Settings, args: argparse.Namespace) -> int:
    """Writes and loads call transcripts for each date, stopping after max-calls. Calls AI_COMPLETE."""
    from wealth_pipeline.writers import calls

    return _write_with_model(settings, args, calls.write_for_date, "call transcripts", args.max_calls)


def cmd_catch_up(settings: Settings, args: argparse.Namespace) -> int:
    """Runs the catch_up flow: loads every pending date, then builds silver, gold and AML."""
    from wealth_pipeline.batch_lock import BatchBusy, PrefectServerUnavailable
    from wealth_pipeline.flows.daily import catch_up

    try:
        done = catch_up(through=args.through, build=not args.no_build)
    except (PrefectServerUnavailable, BatchBusy) as error:
        print(error, file=sys.stderr)
        return 3
    loaded = f"Loaded {len(done)} dates" + (f", {done[0]} to {done[-1]}" if done else ": none were pending")
    print(loaded + ("." if args.no_build else ", then built silver, gold and AML."))
    return 0


def cmd_serve(settings: Settings, args: argparse.Namespace) -> int:
    from wealth_pipeline import serve

    serve.main()
    return 0


# -- the parser ----------------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="wealth", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)

    def with_range(sub: argparse.ArgumentParser) -> argparse.ArgumentParser:
        sub.add_argument("--start", type=_date, help="first date; the history's first trading day by default")
        sub.add_argument("--end", type=_date, help="last date; the history's last trading day by default")
        return sub

    fetch = with_range(commands.add_parser("fetch-market", help="download Yahoo data for dates not yet delivered (Yahoo)"))
    fetch.add_argument(
        "--local-only",
        action="store_true",
        help="skip the stage check, for the first download, when nothing is on the stage (no Snowflake)",
    )
    fetch.set_defaults(run=cmd_fetch_market)

    with_range(commands.add_parser("check-market", help="check fetched files before upload (local only)")).set_defaults(
        run=cmd_check_market
    )
    with_range(commands.add_parser("load-market", help="PUT, COPY and audit fetched dates (Snowflake, Prefect)")).set_defaults(
        run=_locked(cmd_load_market)
    )

    commands.add_parser("world", help="write the access mapping files (local only)").set_defaults(run=cmd_world)

    replay = commands.add_parser("replay-check", help="replay the history on the recorded closes and print totals (Snowflake, read-only)")
    replay.add_argument("--through", type=_date, help="last date; the history's last trading day by default")
    replay.set_defaults(run=cmd_replay_check)

    run = commands.add_parser(
        "run-dates", help="run dates through the whole daily flow, outside a served flow (Yahoo, Snowflake, Prefect)"
    )
    run.add_argument("--start", type=_date, required=True, help="first date")
    run.add_argument("--end", type=_date, help="last date; the start by default")
    run.add_argument(
        "--notes", action="store_true", help="also write notes, emails and call transcripts, if NOTES_MODEL is set (AI)"
    )
    run.set_defaults(run=_locked(cmd_run_dates))

    catch = commands.add_parser(
        "catch-up",
        help="bring the project up to date before using it: load pending dates, then build (Yahoo, Snowflake, AI, Prefect)",
    )
    catch.add_argument("--through", type=_date, help="last date; the demo's today by default")
    catch.add_argument("--no-build", action="store_true", help="load the dates only; skip the dbt build")
    catch.set_defaults(run=cmd_catch_up)

    pending = commands.add_parser("pending", help="list the dates catch_up would run (Snowflake, read-only)")
    pending.add_argument("--through", type=_date, help="last date; the demo's today by default")
    pending.set_defaults(run=cmd_pending)

    ips = commands.add_parser("ips", help="write the policy statement PDFs (local; with --upload, Snowflake)")
    ips.add_argument("--upload", action="store_true", help="also upload them to the docs stage as the ingest service")
    ips.set_defaults(run=cmd_ips)

    sample = commands.add_parser("notes-sample", help="write sample notes with each candidate model (Snowflake, AI)")
    sample.add_argument("--models", required=True, help="comma-separated model names, as AI_COMPLETE takes them")
    sample.add_argument("--date", type=_date, help="the date to sample; the history's 61st trading day by default")
    sample.add_argument("--count", type=int, default=3, help="notes per model; 3 by default")
    sample.set_defaults(run=cmd_notes_sample)

    notes = with_range(commands.add_parser("notes", help="write and load notes for dates (Snowflake, AI, Prefect)"))
    notes.add_argument("--max-notes", type=int, help="stop after the date that reaches this many notes")
    notes.set_defaults(run=_locked(cmd_notes))

    calls = with_range(commands.add_parser("calls", help="write and load call transcripts for dates (Snowflake, AI, Prefect)"))
    calls.add_argument("--max-calls", type=int, help="stop after the date that reaches this many calls")
    calls.set_defaults(run=_locked(cmd_calls))

    commands.add_parser("serve", help="serve the Prefect flows to the local Prefect server").set_defaults(run=cmd_serve)
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    args = build_parser().parse_args(argv)
    return args.run(Settings(), args)


if __name__ == "__main__":
    raise SystemExit(main())
