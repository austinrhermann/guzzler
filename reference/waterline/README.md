# Waterline

A macOS menu bar app that shows your Claude usage as **water consumed**, with
the icon filling up like a graduated cylinder over the course of the day.

```
  WATERLINE  today

  6 glasses  of water
  1.42 L

  menu bar   ▽ ×6
  0.4 glasses to 7

  ████████████████████░░░░░░░░   71%  into this glass

  tokens         24,881,402
    input             41,208
    cache write      612,940
    cache read    23,802,114
    output           425,140
  energy             455.1 Wh
  requests               287
```

## Status

**Prototype stage.** The Python reference implementation works and the math is
cross-checked against published figures. The Swift menu bar app is next — see
[`CLAUDE.md`](CLAUDE.md) for the build brief.

| Piece | State |
|---|---|
| `prototype/water_model.py` | done, validated |
| `prototype/waterline.py` | done — CLI, works on real logs today |
| `studio/icon-studio.html` | done — live wave-tuning bench with Swift export |
| `docs/WATER_MATH.md` | done — derivation and sources |
| Swift menu bar app | not started |

## Try it now

Requires Python 3.10+. No dependencies, no network access, nothing leaves your
machine.

```bash
python3 prototype/waterline.py                              # today
python3 prototype/waterline.py --range all --by-day         # full history
python3 prototype/waterline.py --range lifetime             # the odometer — see below
python3 prototype/waterline.py --compare-presets            # the honest spread
python3 prototype/waterline.py --watch                      # live gauge
python3 prototype/waterline.py --json                       # machine-readable
```

### Units

Two vessels, and a multiplier that does the scaling:

| Vessel | Size | Hands off |
|---|---|---|
| glass | 8 fl oz · 236.6 mL | past 32 glasses |
| 1-gallon jug | 128 fl oz · 3.785 L | top of the ladder — `×N` just keeps going |

The menu bar shows the vessel plus `×N`. A lone vessel means one, so there is no
`×1`. Below one glass it shows millilitres, because "0.4 glasses" reads worse
than "88 mL".

**The handoff is exact.** A US fluid ounce is *defined* as 29.5735295625 mL, so a
128 oz gallon is precisely 16 of the 8 oz glasses, and 32 glasses is precisely
2 gallons. `×31` glasses becomes `×2` jugs with nothing lost and no flicker at
the boundary. Round those constants and it breaks.

At a measured ~1 L/day:

| span | menu bar |
|---|---|
| a day | glass ×4 |
| a week | glass ×30 |
| a month | jug ×8 |
| a year | jug ×99 |
| a decade | jug ×993 |

Counts **truncate**, never round — the headline can't read "31 glasses" while
the multiplier says `×30`.

It reads Claude Code's local transcripts at `~/.claude/projects/**/*.jsonl`.
No API key, no session key, no login. If your logs live elsewhere, pass
`--logs PATH` or set `$WATERLINE_LOGS`.

To tune the menu bar graphic, open `studio/icon-studio.html` in a browser. It
renders the icon at true 24pt menu bar scale against light and dark bars, with a
12× inspector and an oscilloscope trace of the surface function, and exports the
tuned constants as Swift.

## Lifetime vs. all-time

`--range all` scans whatever transcript files currently exist on disk. That's
not quite the same thing as *lifetime* — if a project folder gets deleted or
Claude Code ever prunes an old session, `all` loses that history too, because
it only ever sees what's currently there.

`--range lifetime` is different: it's a small ledger at
`~/.waterline/ledger.json` that only ever grows. Every run, it reads each
transcript file starting from the byte offset it stopped at last time — never
re-reading old bytes — and folds any new usage into a running total. Delete
the source file tomorrow and the total doesn't move; it already counted what
was there. Rotate or truncate a file and it just resumes from the top of
whatever's there now, without re-adding what it already counted before.

The ledger updates automatically on every run (add `--no-ledger` to skip it),
so it stays current even if you mostly just check `--range today`.

**The one real caveat:** this can only tally usage from when you first ran
Waterline forward. Anything already deleted before that is gone — there's no
way to see tokens nobody ever observed. The CLI shows a "tracked since" date
so this is never a silent gap.

```bash
python3 prototype/waterline.py --range lifetime            # the odometer
python3 prototype/waterline.py --range lifetime --json     # tracked_since, files_tracked
python3 prototype/waterline.py --ledger /path/to/ledger.json --range lifetime
```

`--by-day` isn't available in lifetime mode — the ledger keeps a running total,
not a day-by-day history. Use `--range all --by-day` for that, bounded to
whatever logs currently exist.

## How the number is calculated

Five multiplications, every constant sourced and tunable:

```
tokens → accelerator energy → IT energy → facility energy → water
```

Token classes are weighted — a cache read is a KV tier transfer, not a forward
pass, and is nearly free; residency is charged once, at write, instead. A
decode-attention cross term scales with context length × output tokens, which
matters a lot for agentic coding traffic. Water is reported as two numbers,
always: onsite cooling (WUE) and offsite generation water (WIF) — the second
is the larger tap and the one most estimates forget.

A median chat prompt lands at **1.29 mL total** (0.13 mL onsite-only) on the
default preset. Google's published figure for a median Gemini prompt is
0.26 mL cooling-only; academic estimates for comparable workloads run
10–50 mL total. Sitting between the operator's number and the researchers' is
where an independent estimate should be.

Full derivation, sources — including
[UNU-INWEH (2026)](https://unu.edu/inweh/collection/environmental-cost-of-AIs-Enrgy-Use-Carbon-water-and-land-footprints)
— and the eight presets plus a per-country grid-water table:
[`docs/WATER_MATH.md`](docs/WATER_MATH.md).

## What this is not

This is an **estimate, accurate to roughly an order of magnitude.** It is not a
measurement, and it is not Anthropic's data.

Excluded: model training, chip fabrication, watershed stress and seasonality,
and water withdrawal (these are consumption figures). Anthropic doesn't publish
per-token energy or per-facility water, so the presets bracket a plausible range
rather than describing real infrastructure. Batching and utilisation alone swing
per-token energy by 8–20×.

`--compare-presets` exists to make that uncertainty visible instead of hiding
it. Please don't screenshot a single number as fact.

Not affiliated with, endorsed by, or sponsored by Anthropic. Claude is a
trademark of Anthropic PBC.

## Credits

The menu bar app concept follows
[hamed-elfayome/Claude-Usage-Tracker](https://github.com/hamed-elfayome/Claude-Usage-Tracker),
which tracks usage percentages. Waterline needed token counts instead, so it
reads the local transcripts rather than the usage API.

MIT.
