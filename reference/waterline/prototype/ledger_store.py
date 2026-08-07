#!/usr/bin/env python3
"""
Waterline — the lifetime ledger.

`--range all` scans whatever transcript files currently exist on disk. That
is NOT the same thing as lifetime usage: Claude Code's local logs are not
guaranteed to stick around forever, and a deleted project folder or a pruned
old session takes its token history down with it if all you ever do is
re-scan what's currently there.

The ledger is the fix: a small on-disk running total that only ever grows.
Every time Waterline runs, it reads each transcript file starting from the
byte offset it stopped at last time — never re-reading old bytes — and adds
whatever new usage it finds to the running total. Once a token is counted,
it stays counted, whether or not the source file is still around tomorrow.

Caveat, and it's an important one: this can only tally usage from the point
you start running Waterline onward. Anything already pruned or deleted
before your first run is gone and unrecoverable — there is no way to see
tokens that were never observed.
"""

from __future__ import annotations

import json
import os
import tempfile
from datetime import datetime, timezone
from pathlib import Path

SCHEMA = "waterline-ledger/v1"
DEFAULT_LEDGER_PATH = Path.home() / ".waterline" / "ledger.json"


def empty_ledger() -> dict:
    now = datetime.now().astimezone().isoformat()
    return {
        "schema": SCHEMA,
        "created_at": now,
        "updated_at": now,
        "requests": 0,
        "first_event": None,
        "last_event": None,
        # model_class -> {"input": N, "cache_write_5m": N, ...}
        "tokens_by_model": {},
        # absolute file path -> {"offset": bytes already processed, "size": file size at that time}
        "files": {},
    }


def load_ledger(path: Path) -> dict:
    """Load the ledger, or start a fresh one if it's missing, corrupt, or an
    unrecognised schema. A corrupt ledger is not worth crashing over — losing
    the running total is bad, but crashing the whole tool is worse."""
    try:
        with path.open("r", encoding="utf-8") as fh:
            data = json.load(fh)
        if not isinstance(data, dict) or data.get("schema") != SCHEMA:
            return empty_ledger()
        data.setdefault("tokens_by_model", {})
        data.setdefault("files", {})
        return data
    except (OSError, json.JSONDecodeError, ValueError):
        return empty_ledger()


def save_ledger(path: Path, ledger: dict) -> None:
    """Atomic write: temp file in the same directory, then os.replace. A
    process that dies mid-write must never leave a half-written ledger."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(
        dir=str(path.parent), prefix=".ledger-", suffix=".tmp"
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(ledger, fh, indent=2, sort_keys=True)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, path)
    except BaseException:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def merge_token_counts(existing: dict, counts_dict: dict) -> dict:
    """Add a TokenCounts.as_dict() into an existing per-model tally, in place."""
    for k, v in counts_dict.items():
        existing[k] = existing.get(k, 0) + v
    return existing


def note_event(ledger: dict, model_class: str, counts_dict: dict, ts: datetime) -> None:
    """Fold one usage event into the ledger's running totals."""
    bucket = ledger["tokens_by_model"].setdefault(model_class, {})
    merge_token_counts(bucket, counts_dict)
    ledger["requests"] += 1
    ts_iso = ts.astimezone(timezone.utc).isoformat()
    if ledger["first_event"] is None or ts_iso < ledger["first_event"]:
        ledger["first_event"] = ts_iso
    if ledger["last_event"] is None or ts_iso > ledger["last_event"]:
        ledger["last_event"] = ts_iso


def file_entry(ledger: dict, key: str) -> dict:
    return ledger["files"].get(key, {"offset": 0, "size": 0})


def set_file_entry(ledger: dict, key: str, offset: int, size: int) -> None:
    ledger["files"][key] = {"offset": offset, "size": size}
