#!/usr/bin/env python3
"""
Generate synthetic Claude Code transcripts that match the real JSONL shape,
so the parser and math can be exercised without touching a real ~/.claude.

    python3 make_fixtures.py ./synthetic
"""

import json
import random
import sys
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

random.seed(1984)  # the 230CE

MODELS = [
    ("claude-opus-4-6-20260101", 0.35),
    ("claude-sonnet-4-6-20260101", 0.60),
    ("claude-haiku-4-5-20251001", 0.05),
]

PROJECTS = [
    "-Users-austin-dev-nutrient-website",
    "-Users-austin-dev-remotion-ad-generator",
    "-Users-austin-tools-lottie2svg",
]


def pick_model():
    r = random.random()
    acc = 0.0
    for name, w in MODELS:
        acc += w
        if r <= acc:
            return name
    return MODELS[-1][0]


def make_turn(ts: datetime, model: str, cache_warm: bool) -> dict:
    """One assistant turn with a plausible agentic-coding usage profile."""
    if cache_warm:
        cache_read = random.randint(25_000, 190_000)
        cache_write = random.randint(0, 4_000)
        inp = random.randint(2, 60)
    else:
        cache_read = 0
        cache_write = random.randint(8_000, 45_000)
        inp = random.randint(200, 2_500)

    out = random.randint(60, 3_500)

    return {
        "type": "assistant",
        "uuid": str(uuid.uuid4()),
        "timestamp": ts.astimezone(timezone.utc)
        .isoformat()
        .replace("+00:00", "Z"),
        "sessionId": None,  # filled by caller
        "requestId": "req_" + uuid.uuid4().hex[:20],
        "cwd": "/Users/austin/dev/thing",
        "message": {
            "id": "msg_" + uuid.uuid4().hex[:22],
            "type": "message",
            "role": "assistant",
            "model": model,
            "content": [{"type": "text", "text": "..."}],
            "usage": {
                "input_tokens": inp,
                "cache_creation_input_tokens": cache_write,
                "cache_read_input_tokens": cache_read,
                "output_tokens": out,
                "service_tier": "standard",
            },
        },
    }


def make_session(start: datetime, out_dir: Path) -> None:
    project = random.choice(PROJECTS)
    pdir = out_dir / project
    pdir.mkdir(parents=True, exist_ok=True)
    session_id = str(uuid.uuid4())
    path = pdir / f"{session_id}.jsonl"

    model = pick_model()
    turns = random.randint(8, 70)
    ts = start
    lines = []

    # A user message with no usage block, to prove the parser skips it.
    lines.append(json.dumps({
        "type": "user",
        "uuid": str(uuid.uuid4()),
        "timestamp": ts.astimezone(timezone.utc).isoformat().replace("+00:00", "Z"),
        "sessionId": session_id,
        "message": {"role": "user", "content": "fix the easing bug"},
    }))

    for i in range(turns):
        ts += timedelta(seconds=random.randint(8, 180))
        turn = make_turn(ts, model, cache_warm=(i > 0))
        turn["sessionId"] = session_id
        line = json.dumps(turn)
        lines.append(line)
        # Occasionally emit an exact duplicate line — real logs do this on
        # resume/replay, and the deduper must catch it.
        if random.random() < 0.06:
            lines.append(line)

    path.write_text("\n".join(lines) + "\n")


def main() -> int:
    out_dir = Path(sys.argv[1] if len(sys.argv) > 1 else "synthetic")
    if out_dir.exists():
        import shutil
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True)

    now = datetime.now().astimezone()
    # 21 days of history, a few sessions most days, heavier on weekdays.
    for day_offset in range(21, -1, -1):
        day = now - timedelta(days=day_offset)
        weekday = day.weekday()
        n_sessions = random.randint(1, 5) if weekday < 5 else random.randint(0, 2)
        for _ in range(n_sessions):
            hour = random.randint(8, 22)
            start = day.replace(hour=hour, minute=random.randint(0, 59),
                                second=0, microsecond=0)
            if start > now:
                continue
            make_session(start, out_dir)

    n = len(list(out_dir.rglob("*.jsonl")))
    print(f"wrote {n} synthetic session files to {out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
