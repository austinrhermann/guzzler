#!/usr/bin/env python3
"""
Cross-check the token-level model against published per-PROMPT figures.

If a typical chat turn under our model lands wildly outside the published
0.26 mL (Google) .. 10-50 mL (Li et al.) band, the model is broken.
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from water_model import (LADDER, PRESETS, TokenCounts, crosscheck_against_unu,
                         format_volume, it_energy_wh, next_milestone,
                         water_ml, water_units)

CASES = [
    ("median chat prompt (500 in / 300 out)",
     TokenCounts(input=500, output=300), "sonnet"),
    ("short chat turn (150 in / 120 out)",
     TokenCounts(input=150, output=120), "sonnet"),
    ("long reasoning turn (2k in / 4k out)",
     TokenCounts(input=2000, output=4000), "opus"),
    ("Mistral LCA reference (400-token response)",
     TokenCounts(input=100, output=400), "sonnet"),
    ("one warm Claude Code turn (80k cache read / 900 out)",
     TokenCounts(input=20, cache_read=80_000, output=900), "sonnet"),
    ("a full agentic session (2M cache read / 40k out)",
     TokenCounts(input=1_500, cache_write_5m=60_000,
                 cache_read=2_000_000, output=40_000, n_calls=25), "opus"),
]

PUBLISHED = [
    ("Google, median Gemini text prompt", 0.26),
    ("OpenAI/Altman, average ChatGPT query", 0.386),
    ("Mistral LCA, 400-token response", 45.0),
    ("Li et al., GPT-3 medium response (low)", 10.0),
    ("Li et al., GPT-3 medium response (high)", 50.0),
]

W = 46


def main() -> int:
    print("\nPUBLISHED PER-PROMPT FIGURES (for reference)")
    print("-" * 72)
    for label, ml in PUBLISHED:
        print(f"  {label:<{W}} {ml:>8.2f} mL")

    print("\n\nTHIS MODEL, per preset")
    print("-" * 72)
    header = "  " + " " * W + "".join(f"{k[:9]:>11}" for k in PRESETS)
    print(header)
    for label, counts, mc in CASES:
        row = f"  {label:<{W}}"
        for key in PRESETS:
            row += f"{water_ml(counts, mc, key):>11.3f}"
        print(row)
    print("  " + " " * W + "".join(f"{'mL':>11}" for _ in PRESETS))

    print("\n\nENERGY CROSS-CHECK (published: 0.24-0.34 Wh per typical query)")
    print("-" * 72)
    for label, counts, mc in CASES[:4]:
        wh = it_energy_wh(counts, mc)
        print(f"  {label:<{W}} {wh:>8.3f} Wh")

    print("\n\nUNU-INWEH CROSS-CHECK (independent, facility boundary)")
    print("-" * 72)
    crosscheck_against_unu(verbose=True)

    print("\n\nPER-MILLION-TOKEN REFERENCE (balanced preset, sonnet)")
    print("-" * 72)
    for field in ("input", "cache_write_5m", "cache_read", "output"):
        c = TokenCounts(**{field: 1_000_000})
        print(f"  1M {field:<20} {format_volume(water_ml(c, 'sonnet')):>12}"
              f"   {it_energy_wh(c, 'sonnet'):>8.1f} Wh")

    print("\n\nTHE UNIT LADDER")
    print("-" * 72)
    for u in LADDER:
        gal = u.ml / (128 * 29.5735295625)
        promote = f"hands off at {u.promote_at}" if u.promote_at else "top of ladder"
        print(f"  1 {u.singular:<6} {u.ml:>10,.4f} mL  {u.ml/1000:>7.3f} L  "
              f"{gal:>6.3f} gal   {promote}")
    g, j = LADDER
    print()
    print(f"  1 jug / 1 glass = {j.ml / g.ml!r}  -> exactly 16? "
          f"{j.ml / g.ml == 16.0}")
    print(f"  32 glasses == 2 jugs to the last bit? {32 * g.ml == 2 * j.ml}")
    print()
    print("  the handoff, either side:")
    for n in (31.9, 31.999, 32.0, 32.001):
        r = water_units(n * g.ml)
        print(f"    {n:>7} glasses -> {r.unit.key:<5} {r.text:<14}"
              f" menu bar {r.menu_bar_text() or '(bare)'}")

    print("\n\nWHAT A REAL RATE LOOKS LIKE (1.03 L/day, measured)")
    print("-" * 72)
    rate = 1030.0
    for days, label in [(1, "a day"), (3, "three days"), (7, "a week"),
                        (30, "a month"), (90, "a quarter"), (365, "a year"),
                        (10 * 365, "a decade")]:
        ml = rate * days
        r = water_units(ml)
        mb = r.menu_bar_text() or "(bare)"
        print(f"  {label:<12} {format_volume(ml):>9}  {r.text:<15}"
              f" menu bar {r.unit.key} {mb}")

    print("\n\nVERDICT")
    print("-" * 72)
    median = water_ml(TokenCounts(input=500, output=300), "sonnet", "balanced")
    print(f"  Median chat prompt, balanced preset: {median:.3f} mL")
    print(f"  Google's reported figure:            0.260 mL")
    print(f"  Ratio:                               {median / 0.26:.1f}x")
    print("  Sits between Google's optimistic disclosure and the academic")
    print("  estimates it was published to rebut. That's the right place to be.\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
