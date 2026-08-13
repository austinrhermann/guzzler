#!/usr/bin/env python3
"""
Waterline — how much water did your Claude tokens drink?

Reads Claude Code's local transcript logs (~/.claude/projects/**/*.jsonl),
counts real tokens, and converts them to an estimated water footprint.

    python3 waterline.py                    # today
    python3 waterline.py --range week
    python3 waterline.py --range all --by-day
    python3 waterline.py --preset legacy_pessimistic
    python3 waterline.py --compare-presets
    python3 waterline.py --json             # machine-readable, for the Swift app
    python3 waterline.py --watch            # live-updating terminal gauge

No network calls. Nothing leaves the machine.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Iterator

sys.path.insert(0, str(Path(__file__).parent))
from water_model import (  # noqa: E402
    DEFAULT_PRESET,
    LADDER,
    PRESETS,
    TokenCounts,
    classify_model,
    format_volume,
    it_energy_wh,
    next_milestone,
    water_breakdown,
    water_ml,
    water_units,
)
import ledger_store  # noqa: E402

SESSION_WINDOW_HOURS = 5

DEFAULT_LOG_ROOTS = [
    Path.home() / ".claude" / "projects",
    Path.home() / ".config" / "claude" / "projects",
]


# ---------------------------------------------------------------------------
# Reading the logs
# ---------------------------------------------------------------------------


@dataclass
class UsageEvent:
    ts: datetime
    model_class: str
    model_raw: str
    counts: TokenCounts
    project: str
    dedup_key: str


def _find_usage(obj) -> dict | None:
    """
    Walk a decoded JSONL line looking for a token-usage dict.

    Deliberately structural rather than path-based: Claude Code's transcript
    schema has moved around between versions, and this survives that.
    """
    if isinstance(obj, dict):
        if "usage" in obj and isinstance(obj["usage"], dict):
            u = obj["usage"]
            if any(k in u for k in ("input_tokens", "output_tokens")):
                return u
        for v in obj.values():
            found = _find_usage(v)
            if found is not None:
                return found
    elif isinstance(obj, list):
        for v in obj:
            found = _find_usage(v)
            if found is not None:
                return found
    return None


def _find_first(obj, keys: tuple[str, ...]) -> str | None:
    if isinstance(obj, dict):
        for k in keys:
            v = obj.get(k)
            if isinstance(v, str) and v:
                return v
        for v in obj.values():
            found = _find_first(v, keys)
            if found:
                return found
    elif isinstance(obj, list):
        for v in obj:
            found = _find_first(v, keys)
            if found:
                return found
    return None


def _parse_ts(raw: str | None) -> datetime | None:
    if not raw:
        return None
    try:
        return datetime.fromisoformat(raw.replace("Z", "+00:00")).astimezone()
    except (ValueError, TypeError):
        return None


def _parse_line(raw_line: str, project: str) -> UsageEvent | None:
    """Parse one JSONL line into a UsageEvent, or None if it's not one.

    Shared by the full scanner (iter_events) and the incremental ledger
    scanner (scan_new_events) so the two can never drift apart on what
    counts as a billable event.
    """
    line = raw_line.strip()
    if not line or line[0] != "{":
        return None
    try:
        obj = json.loads(line)
    except json.JSONDecodeError:
        return None

    usage = _find_usage(obj)
    if not usage:
        return None

    ts = _parse_ts(_find_first(obj, ("timestamp", "created_at")))
    if ts is None:
        return None

    msg_id = _find_first(obj, ("id",)) or ""
    req_id = _find_first(obj, ("requestId", "request_id")) or ""
    dedup = f"{msg_id}|{req_id}"

    model_raw = _find_first(obj, ("model",)) or ""
    counts = TokenCounts(
        input=int(usage.get("input_tokens") or 0),
        cache_write_5m=int(usage.get("cache_creation_input_tokens") or 0),
        cache_write_1h=int(
            (usage.get("cache_creation") or {}).get("ephemeral_1h_input_tokens") or 0
        ),
        cache_read=int(usage.get("cache_read_input_tokens") or 0),
        output=int(usage.get("output_tokens") or 0),
        n_calls=1,  # this TokenCounts represents exactly one parsed line/call
    )
    if counts.total() == 0:
        return None

    return UsageEvent(
        ts=ts,
        model_class=classify_model(model_raw),
        model_raw=model_raw,
        counts=counts,
        project=project,
        dedup_key=dedup,
    )


def iter_events(roots: list[Path]) -> Iterator[UsageEvent]:
    seen: set[str] = set()
    files: list[Path] = []
    for root in roots:
        if root.exists():
            files.extend(sorted(root.rglob("*.jsonl")))

    if not files:
        return

    for path in files:
        project = path.parent.name
        try:
            with path.open("r", encoding="utf-8", errors="replace") as fh:
                for raw_line in fh:
                    ev = _parse_line(raw_line, project)
                    if ev is None:
                        continue
                    # A retried request reuses the message id but not the
                    # request id (and vice versa); only skip when we've seen
                    # both.
                    if ev.dedup_key != "|" and ev.dedup_key in seen:
                        continue
                    seen.add(ev.dedup_key)
                    yield ev
        except OSError:
            continue


# ---------------------------------------------------------------------------
# The lifetime ledger — incremental, byte-offset-aware scanning
# ---------------------------------------------------------------------------


def scan_new_events(path: Path, start_offset: int) -> tuple[list[UsageEvent], int]:
    """
    Read only the bytes appended to `path` since `start_offset`.

    Returns (events, new_offset). `new_offset` stops at the last complete
    newline found in the new bytes — if the file's final line has no
    trailing newline yet (a session still being actively written), that
    partial line is left unprocessed and will be picked up whole next time.
    This is the only safe way to tail a file that another process might
    still be appending to mid-read.
    """
    project = path.parent.name
    try:
        with path.open("rb") as fh:
            fh.seek(start_offset)
            chunk = fh.read()
    except OSError:
        return [], start_offset

    if not chunk:
        return [], start_offset

    last_nl = chunk.rfind(b"\n")
    if last_nl == -1:
        return [], start_offset  # no complete line yet; wait for more data

    safe_bytes = chunk[: last_nl + 1]
    new_offset = start_offset + last_nl + 1

    seen: set[str] = set()
    events: list[UsageEvent] = []
    text = safe_bytes.decode("utf-8", errors="replace")
    for raw_line in text.split("\n"):
        ev = _parse_line(raw_line, project)
        if ev is None:
            continue
        if ev.dedup_key != "|" and ev.dedup_key in seen:
            continue
        seen.add(ev.dedup_key)
        events.append(ev)

    return events, new_offset


def update_ledger_for_roots(roots: list[Path], ledger_path: Path) -> dict:
    """
    Advance the lifetime ledger by scanning only new bytes in every
    transcript file, folding any new usage into the running total, and
    persisting the result. Safe to call on every invocation — after the
    first pass, files with nothing new cost one stat() call each.
    """
    ledger = ledger_store.load_ledger(ledger_path)

    all_files: list[Path] = []
    for root in roots:
        if root.exists():
            all_files.extend(sorted(root.rglob("*.jsonl")))

    for file_path in all_files:
        key = str(file_path.resolve())
        entry = ledger_store.file_entry(ledger, key)

        try:
            size = file_path.stat().st_size
        except OSError:
            continue

        if size < entry["offset"]:
            # File is smaller than what we'd already processed — it was
            # truncated or rotated. Whatever we already counted from the old
            # content stays counted (that's the whole point of a ledger);
            # we just resume from the top of what's there now.
            entry = {"offset": 0, "size": 0}

        if size <= entry["offset"]:
            continue  # nothing new

        events, new_offset = scan_new_events(file_path, entry["offset"])
        for ev in events:
            ledger_store.note_event(ledger, ev.model_class, ev.counts.as_dict(), ev.ts)
        ledger_store.set_file_entry(ledger, key, new_offset, size)

    ledger["updated_at"] = datetime.now().astimezone().isoformat()
    ledger_store.save_ledger(ledger_path, ledger)
    return ledger


def build_bucket_from_ledger(ledger: dict) -> "Bucket":
    """Turn the ledger's running totals into a Bucket, so every existing
    render/JSON code path works on lifetime data without modification."""
    bucket = Bucket()
    for mc, counts_dict in ledger["tokens_by_model"].items():
        bucket.counts_by_model[mc] = TokenCounts(**counts_dict)
    bucket.events = ledger["requests"]
    if ledger["first_event"]:
        bucket.first_ts = datetime.fromisoformat(ledger["first_event"])
    if ledger["last_event"]:
        bucket.last_ts = datetime.fromisoformat(ledger["last_event"])
    return bucket


# ---------------------------------------------------------------------------
# Aggregation
# ---------------------------------------------------------------------------


@dataclass
class Bucket:
    counts_by_model: dict = field(default_factory=lambda: defaultdict(TokenCounts))
    first_ts: datetime | None = None
    last_ts: datetime | None = None
    events: int = 0

    def add(self, ev: UsageEvent) -> None:
        self.counts_by_model[ev.model_class] = (
            self.counts_by_model[ev.model_class] + ev.counts
        )
        self.events += 1
        if self.first_ts is None or ev.ts < self.first_ts:
            self.first_ts = ev.ts
        if self.last_ts is None or ev.ts > self.last_ts:
            self.last_ts = ev.ts

    def total_counts(self) -> TokenCounts:
        out = TokenCounts()
        for c in self.counts_by_model.values():
            out = out + c
        return out

    def water_ml(self, preset: str) -> float:
        return sum(
            water_ml(c, model_class=mc, preset=preset)
            for mc, c in self.counts_by_model.items()
        )

    def energy_wh(self) -> float:
        return sum(
            it_energy_wh(c, model_class=mc)
            for mc, c in self.counts_by_model.items()
        )


def session_block_start(ts: datetime) -> datetime:
    """Floor a timestamp into a 5-hour block anchored on the hour, UTC."""
    utc = ts.astimezone(timezone.utc)
    floored = utc.replace(minute=0, second=0, microsecond=0)
    block = (floored.hour // SESSION_WINDOW_HOURS) * SESSION_WINDOW_HOURS
    return floored.replace(hour=block)


def cutoff_for(range_key: str) -> datetime | None:
    now = datetime.now().astimezone()
    if range_key == "today":
        return now.replace(hour=0, minute=0, second=0, microsecond=0)
    if range_key == "session":
        return now - timedelta(hours=SESSION_WINDOW_HOURS)
    if range_key == "week":
        return now - timedelta(days=7)
    if range_key == "month":
        return now - timedelta(days=30)
    return None  # all


# ---------------------------------------------------------------------------
# Rendering
# ---------------------------------------------------------------------------

RESET = "\033[0m"
DIM = "\033[2m"
BOLD = "\033[1m"
CYAN = "\033[38;5;44m"
BLUE = "\033[38;5;39m"
AMBER = "\033[38;5;214m"


def gauge(fraction: float, width: int = 28) -> str:
    """A horizontal water-level bar, for the terminal. Just fill, no thresholds."""
    fraction = max(0.0, min(1.0, fraction))
    filled = int(round(fraction * width))
    return (
        f"{CYAN}{'█' * filled}{RESET}{DIM}{'░' * (width - filled)}{RESET} "
        f"{fraction * 100:4.0f}%"
    )


# Rough stand-ins for the real glyphs, just so the CLI can show what the
# menu bar would be displaying. The actual vessels live in the icon studio.
VESSEL_GLYPH = {"glass": "\u25bd", "jug": "\u25b3"}


def menu_bar_preview(reading) -> str:
    """What the status item would show: vessel glyph plus optional multiplier."""
    if reading.unit is None:
        return f"{DIM}{VESSEL_GLYPH['glass']}{RESET}  {DIM}(part filled){RESET}"
    glyph = VESSEL_GLYPH.get(reading.unit.key, "?")
    mult = reading.menu_bar_text()
    label = reading.unit.singular if reading.unit.key == "glass" else "jug"
    tail = f" {BOLD}{mult}{RESET}" if mult else f"  {DIM}(bare {label}){RESET}"
    return f"{CYAN}{glyph}{RESET}{tail}"


def render_summary(bucket: Bucket, preset: str, range_label: str) -> str:
    total = bucket.total_counts()
    ml = bucket.water_ml(preset)
    wh = bucket.energy_wh()
    p = PRESETS[preset]
    reading = water_units(ml)

    lines = []
    lines.append("")
    lines.append(f"  {BOLD}{BLUE}WATERLINE{RESET}  {DIM}{range_label}{RESET}")
    lines.append("")
    lines.append(f"  {BOLD}{reading.text}{RESET}  {DIM}of water{RESET}")
    if reading.unit is not None:
        lines.append(f"  {DIM}{format_volume(ml)}{RESET}")
    lines.append("")
    lines.append(f"  menu bar   {menu_bar_preview(reading)}")
    milestone = next_milestone(ml)
    if milestone:
        lines.append(f"  {DIM}{milestone}{RESET}")
    lines.append("")
    # Progress into the CURRENT glass or jug — pure usage, no external quota.
    # At tier -1 (below one glass) this is the same fraction as the headline.
    lines.append(f"  {gauge(reading.fraction)}  "
                 f"{DIM}into {'this glass' if reading.tier != 1 else 'this jug'}{RESET}")
    lines.append("")
    lines.append(f"  {DIM}tokens{RESET}       {total.total():>12,}")
    lines.append(f"  {DIM}  input{RESET}      {total.input:>12,}")
    lines.append(f"  {DIM}  cache write{RESET}{total.cache_write_5m + total.cache_write_1h:>12,}")
    lines.append(f"  {DIM}  cache read{RESET} {total.cache_read:>12,}")
    lines.append(f"  {DIM}  output{RESET}     {total.output:>12,}")
    lines.append(f"  {DIM}energy{RESET}       {wh:>11.1f} Wh")
    lines.append(f"  {DIM}requests{RESET}     {bucket.events:>12,}")
    lines.append("")

    by_model = sorted(
        bucket.counts_by_model.items(),
        key=lambda kv: water_ml(kv[1], kv[0], preset),
        reverse=True,
    )
    if len(by_model) > 1:
        lines.append(f"  {DIM}by model{RESET}")
        for mc, counts in by_model:
            mml = water_ml(counts, mc, preset)
            share = mml / ml if ml else 0
            lines.append(
                f"    {mc:<8} {format_volume(mml):>10}  "
                f"{DIM}{share * 100:4.0f}%  {counts.total():>12,} tok{RESET}"
            )
        lines.append("")

    lines.append(f"  {DIM}preset: {p.label} — {p.litres_per_kwh_it():.2f} L/kWh(IT){RESET}")
    lines.append(f"  {DIM}{p.note}{RESET}")
    lines.append("")
    return "\n".join(lines)


def render_by_day(events: list[UsageEvent], preset: str) -> str:
    days: dict[str, Bucket] = defaultdict(Bucket)
    for ev in events:
        days[ev.ts.strftime("%Y-%m-%d")].add(ev)

    peak = max((b.water_ml(preset) for b in days.values()), default=1) or 1
    lines = ["", f"  {BOLD}{BLUE}DAILY{RESET}", ""]
    for day in sorted(days):
        b = days[day]
        ml = b.water_ml(preset)
        bar_w = int(round((ml / peak) * 30))
        lines.append(
            f"  {DIM}{day}{RESET}  {CYAN}{'█' * bar_w}{RESET}"
            f"{' ' * (30 - bar_w)} {water_units(ml).text:>13}"
        )
    lines.append("")
    total_ml = sum(b.water_ml(preset) for b in days.values())
    lines.append(f"  {BOLD}total{RESET}       {water_units(total_ml).text}  "
                 f"{DIM}({format_volume(total_ml)}){RESET}")
    if days:
        avg = total_ml / len(days)
        lines.append(f"  {DIM}daily avg   {water_units(avg).text}"
                     f"  ({format_volume(avg)}){RESET}")
    lines.append("")
    return "\n".join(lines)


def render_preset_comparison(bucket: Bucket) -> str:
    lines = ["", f"  {BOLD}{BLUE}PRESET SPREAD{RESET}", ""]
    for key, p in PRESETS.items():
        ml = bucket.water_ml(key)
        lines.append(
            f"  {p.label:<34} {water_units(ml).text:>14}   "
            f"{DIM}{format_volume(ml):>9}  {p.litres_per_kwh_it():>5.2f} L/kWh{RESET}"
        )
    lines.append("")
    lines.append(f"  {DIM}Same tokens, different infrastructure assumptions.{RESET}")
    lines.append(f"  {DIM}The spread IS the honest answer.{RESET}")
    lines.append("")
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# JSON output — this is the contract the Swift app will consume
# ---------------------------------------------------------------------------


def build_payload(bucket: Bucket, preset: str, range_key: str) -> dict:
    total = bucket.total_counts()
    ml = bucket.water_ml(preset)
    reading = water_units(ml)
    breakdowns = {
        mc: water_breakdown(c, mc, preset)
        for mc, c in bucket.counts_by_model.items()
    }
    return {
        "schema": "waterline/v1",
        "generated_at": datetime.now().astimezone().isoformat(),
        "range": range_key,
        "preset": preset,
        "water_ml": round(ml, 4),
        "water_display": format_volume(ml),
        "unit": {
            "text": reading.text,
            "count": round(reading.count, 4),
            "unit": reading.unit.key if reading.unit else None,
            "tier": reading.tier,
            # Progress into the CURRENT glass or jug. Pure usage — no quota,
            # no daily budget. This is what the menu bar icon should fill to.
            "fraction": round(reading.fraction, 5),
            "multiplier": reading.multiplier,
            "menu_bar_text": reading.menu_bar_text(),
            "vessel": (reading.unit.key if reading.unit else "glass"),
            "milestone": next_milestone(ml),
        },
        "energy_wh_it": round(bucket.energy_wh(), 3),
        "requests": bucket.events,
        "tokens": total.as_dict(),
        "tokens_total": total.total(),
        "first_event": bucket.first_ts.isoformat() if bucket.first_ts else None,
        "last_event": bucket.last_ts.isoformat() if bucket.last_ts else None,
        "by_model": {
            mc: {
                "tokens": c.as_dict(),
                "water_ml": round(water_ml(c, mc, preset), 4),
            }
            for mc, c in bucket.counts_by_model.items()
        },
        "audit": breakdowns,
    }


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def collect(roots: list[Path], range_key: str) -> tuple[Bucket, list[UsageEvent]]:
    cut = cutoff_for(range_key)
    bucket = Bucket()
    kept: list[UsageEvent] = []
    for ev in iter_events(roots):
        if cut and ev.ts < cut:
            continue
        bucket.add(ev)
        kept.append(ev)
    return bucket, kept


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description="Estimate the water footprint of your Claude token usage."
    )
    ap.add_argument("--range", default="today",
                    choices=["session", "today", "week", "month", "all", "lifetime"])
    ap.add_argument("--preset", default=DEFAULT_PRESET, choices=list(PRESETS))
    ap.add_argument("--logs", action="append", type=Path,
                    help="Extra log root to scan (repeatable)")
    ap.add_argument("--ledger", type=Path, default=None,
                    help="Lifetime ledger path (default: "
                         f"{ledger_store.DEFAULT_LEDGER_PATH}, or $WATERLINE_LEDGER)")
    ap.add_argument("--no-ledger", action="store_true",
                    help="Don't update the lifetime ledger this run")
    ap.add_argument("--by-day", action="store_true")
    ap.add_argument("--compare-presets", action="store_true")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--watch", type=float, nargs="?", const=5.0, default=None,
                    metavar="SECONDS", help="Refresh continuously")
    args = ap.parse_args(argv)

    roots = list(DEFAULT_LOG_ROOTS)
    if args.logs:
        roots = list(args.logs) + roots
    env_root = os.environ.get("WATERLINE_LOGS")
    if env_root:
        roots.insert(0, Path(env_root))

    ledger_path = (
        args.ledger
        or (Path(os.environ["WATERLINE_LEDGER"]) if "WATERLINE_LEDGER" in os.environ else None)
        or ledger_store.DEFAULT_LEDGER_PATH
    )

    def once() -> int:
        # Advance the lifetime ledger on every run, not just --range lifetime
        # requests, so it keeps moving forward even if you mostly check
        # --range today. After the first pass this is cheap: one stat() per
        # file, real work only on files with new bytes.
        ledger = None
        if not args.no_ledger:
            ledger = update_ledger_for_roots(roots, ledger_path)

        by_day_unavailable = False
        if args.range == "lifetime":
            if ledger is None:
                ledger = ledger_store.load_ledger(ledger_path)
            bucket = build_bucket_from_ledger(ledger)
            events: list[UsageEvent] = []
            by_day_unavailable = True
        else:
            bucket, events = collect(roots, args.range)

        if bucket.events == 0:
            if args.json:
                print(json.dumps(build_payload(bucket, args.preset, args.range)))
                return 0
            print(f"\n  No usage found in: {args.range}")
            if args.range == "lifetime":
                print(f"  {DIM}The ledger at {ledger_path} is empty — nothing"
                      f" tracked yet.{RESET}")
            print(f"  {DIM}Looked in:{RESET}")
            for r in roots:
                mark = "✓" if r.exists() else "✗"
                print(f"    {mark} {r}")
            print(f"\n  {DIM}Point at a different root with --logs PATH"
                  f" or $WATERLINE_LOGS.{RESET}\n")
            return 1

        if args.json:
            payload = build_payload(bucket, args.preset, args.range)
            if args.range == "lifetime":
                payload["ledger"] = {
                    "path": str(ledger_path),
                    "tracked_since": ledger.get("first_event"),
                    "files_tracked": len(ledger.get("files", {})),
                    "note": "Lifetime tally starts from when Waterline was "
                            "first run — usage from before that, or from logs "
                            "deleted before Waterline saw them, is not "
                            "recoverable.",
                }
            print(json.dumps(payload, indent=2))
            return 0

        label = {
            "session": f"last {SESSION_WINDOW_HOURS}h",
            "today": "today",
            "week": "last 7 days",
            "month": "last 30 days",
            "all": "all time",
            "lifetime": "lifetime",
        }[args.range]

        out = render_summary(bucket, args.preset, label)
        if args.range == "lifetime":
            since = ledger.get("first_event")
            since_str = since[:10] if since else "unknown"
            out += (f"  {DIM}tracked since {since_str} · survives log"
                    f" rotation and deletion, but can't see further back"
                    f" than that{RESET}\n\n")
        if args.by_day:
            if by_day_unavailable:
                out += (f"  {DIM}--by-day isn't available for --range"
                        f" lifetime — the ledger only keeps the running"
                        f" total, not a day-by-day history. Use --range all"
                        f" --by-day for a daily view bounded to whatever"
                        f" logs currently exist.{RESET}\n\n")
            else:
                out += render_by_day(events, args.preset)
        if args.compare_presets:
            out += render_preset_comparison(bucket)
        print(out)
        return 0

    if args.watch is None:
        return once()

    try:
        while True:
            print("\033[2J\033[H", end="")
            once()
            print(f"  {DIM}refreshing every {args.watch:g}s — ctrl-c to quit{RESET}")
            time.sleep(args.watch)
    except KeyboardInterrupt:
        print()
        return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except BrokenPipeError:
        # piping into `head` is normal; don't spew a traceback
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        raise SystemExit(0)
