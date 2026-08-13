# Waterline — build brief

A macOS menu bar app that shows how much **water** your Claude tokens drank,
with the icon filling up like a graduated cylinder as the day goes on.

This repo currently holds a **validated prototype**, not the app. The Python
reference implementation is correct and tested; the Swift app does not exist
yet. Your job is to build it without re-deriving anything that's already settled
here.

## What's already decided (don't relitigate)

- **The unit ladder is fixed.** Two vessels only: an 8 fl oz glass handing off
  at 32 glasses to a 1-gallon jug, with an integer `×N` multiplier carrying all
  further growth. No buckets, no barrels. `water_units()` in `water_model.py` is
  the reference; the studio's JS mirrors it and the two were diffed volume by
  volume until they matched exactly. Four rules that are easy to get wrong:
  - **Use exact fl-oz constants** (`29.5735295625` mL). A gallon is then
    precisely 16 glasses and 32 glasses is precisely 2 jugs, so the handoff
    opens the jug tier on exactly `×2`. Rounded constants make the boundary
    land at 1.9999 jugs and the multiplier flickers between 1 and 2.
  - **Truncate counts, never round.** Rounding lets the popover headline read
    "31 glasses" while the floored menu bar multiplier shows `×30`. Both
    `_fmt_count` and `UnitReading.multiplier` floor, and that agreement is
    regression-tested across 23k volumes.
  - **No `×1`.** Below `MULTIPLIER_FLOOR` the bare vessel says it all.
  - **Below one glass, show millilitres**, not a fractional glass.
- **The math is done and cross-checked.** `prototype/water_model.py` is the
  reference. `docs/WATER_MATH.md` has the derivation and sources. Port the
  numbers exactly; a median chat prompt must come out at 1.29 mL total
  (1.29 mL onsite+offsite; 0.13 mL onsite-only) on the balanced preset.
  `prototype/sanity_check.py` is the regression test — the Swift port must
  reproduce its table.
- **The wave animation is tuned.** `studio/icon-studio.html` is a live bench.
  Open it, dial it in, hit *copy*, and paste the generated `WaveTuning` struct
  and `surfaceOffset(...)` into Swift. Defaults are already good: peak-to-peak
  1.44pt on an 18pt glyph, about 8% of glyph height — visible at menu bar size
  without looking like a washing machine.
- **Token source is Claude Code's local JSONL.** See below; this was the
  central architecture question and it has an answer.

## The data source question (settled)

The app this is modelled on, `hamed-elfayome/Claude-Usage-Tracker`, reads
`GET claude.ai/api/organizations/{org}/usage`. That endpoint returns
`utilization_pct` — **percentages, not token counts.** It cannot feed a water
number. Three options exist:

| Source | Tokens? | Auth | Verdict |
|---|---|---|---|
| `~/.claude/projects/**/*.jsonl` | exact, per-class, per-model | none | **v1** |
| claude.ai `/usage` endpoint | no, % only | session key | v2, gauge mode only |
| Anthropic Admin API usage endpoint | yes, org-level | admin API key | v3, opt-in |

**Ship v1 on the JSONL logs.** They're exact, local, need no credentials, and
cover Claude Code, which is where the tokens actually go. No network access in
v1 at all — that's a feature, say so in the README.

## Architecture

```
WaterlineApp
├── Usage/
│   ├── TranscriptScanner.swift   incremental JSONL tail + dedup
│   ├── UsageStore.swift          daily rollups, persisted cache
│   └── TokenCounts.swift
├── Model/
│   ├── WaterModel.swift          port of water_model.py
│   ├── Preset.swift
│   └── WaterUnits.swift          the ladder: mL -> "6.3 glasses"
├── MenuBar/
│   ├── StatusItemController.swift
│   ├── WaterlineIconView.swift   the custom NSView that draws the wave
│   └── WaveTuning.swift          pasted from the studio
└── UI/
    ├── PopoverView.swift         SwiftUI
    └── SettingsView.swift
```

### Performance — read this before writing the scanner

Measured on the prototype: **~170 ms per MB** of transcript in Python. A real
heavy user's `~/.claude/projects` runs to **hundreds of MB or several GB**,
because every line carries full message text. Naive full re-parsing on every
refresh will hang the app.

Two of the three mitigations below are no longer theoretical — they're
implemented and tested in the Python prototype. **Port them, don't reinvent
them:**

1. **Substring pre-filter before JSON decoding.** Only ~1 line in N carries a
   `usage` block. Check `line.contains("\"usage\"")` first — a byte scan is
   orders of magnitude cheaper than `JSONDecoder`. This alone is most of the
   win. (Not yet in the Python prototype either — it wasn't needed at fixture
   scale, but it matters at real scale. Add it in Swift.)
2. **Byte-offset incremental tailing — implemented.** See
   `prototype/ledger_store.py` (pure persistence: load/save/merge, atomic
   writes via temp-file-then-`os.replace`) and `scan_new_events` /
   `update_ledger_for_roots` in `prototype/waterline.py` (the actual tailing
   logic). Port this exactly; the properties below are regression-tested:
   - **Only reads bytes past the last recorded offset.** Re-running with no
     new data is a no-op past one `stat()` per file.
   - **Never counts a partial trailing line.** `scan_new_events` finds the
     last `\n` in the newly-read chunk and only processes up to there — a
     session still being actively written won't get its in-progress line
     double-counted or corrupted. This is the only safe way to tail a file
     another process might be appending to mid-read.
   - **Truncation/rotation resets to offset 0**, but — critically — this
     never re-adds what was already counted before the rotation, because the
     running total is never recomputed from scratch, only ever added to.
     Old counted bytes are gone from disk; new bytes at the same path get
     counted once, going forward.
   - **Deleting the source file entirely doesn't reduce the total.** The
     ledger's entry for that file just stops advancing. This is the entire
     point — verified explicitly, not incidentally.
3. **Persisted daily rollup cache** in `~/Library/Application Support/Waterline/`
   for the `today` / `week` / `month` views. Startup should paint from cache
   in <100 ms, then reconcile in the background. Days before today are
   immutable once passed — never re-scan them.

**Lifetime ledger vs. daily rollup cache are two different things, don't
conflate them.** The lifetime ledger (above) is a single never-resetting
running total, and it's what makes `--range lifetime` survive log deletion —
that's the whole feature. The daily rollup cache is per-day and still depends
on the day's raw logs existing at the time it's first computed; if Claude Code
prunes a session before the cache ever sees it, that day's contribution is
lost from `all`/`week`/`month` (though NOT from lifetime, if the ledger had
already run since it happened — this is precisely why `--range lifetime` and
`--range all` can diverge over time, and why lifetime is the one to trust for
"how much have I ever used").

Watch for changes with `DispatchSource` / FSEvents on the projects directory,
debounced ~2 s. Don't poll on a timer — except the lifetime ledger update
itself, which is cheap enough (one `stat()` per unchanged file) to run
opportunistically on every popover open or menu bar refresh regardless of
what triggered it.

### Menu bar rendering

Use a **custom `NSView` installed into `statusItem.button`**, not a regenerated
`NSImage` per frame.

Battery discipline is not optional for a menu bar app:

- Animate at **20 fps only** while the level is settling toward a new target,
  or while the popover is open.
- Otherwise drop to a **static render**. Still water is the correct resting
  state, and it looks intentional.
- Suspend entirely on `NSWorkspace.willSleepNotification` and when the menu bar
  is occluded.

Ship colour (non-template image) with a **monochrome/template toggle** in
settings — the studio's `monochrome` flag already previews both. Respect
`NSAppearance` for light/dark.

### Fill mode

**There is no daily budget.** An earlier draft invented a 2000 mL/day quota to
drive the fill level and amber/red thresholds — that was scaffolding from
before the glass→jug ladder existed, and it's gone. Don't reintroduce it.

The vessel fill is `WaterUnit.fraction` — how far into the *current* glass or
jug you are, computed straight from cumulative token usage. Nothing else feeds
it. At 4.3 glasses consumed, the glass glyph is 30% full and the multiplier
shows nothing (below `multiplierFloor`); at 32.7 glasses it's just handed off
to a jug that's 70% full showing `×2`. No colour thresholds — it's just water,
always the same blue. `optsFor()` in the studio is the reference for this.

**Limit mode (v2, separate feature):** claude.ai's own `/usage` endpoint reports
a real session `utilization_pct` against Anthropic's actual rate limits — this
is not invented, it's an externally imposed number, unlike the old daily
budget. If you want a second view showing "how close to my plan's limit," wire
it up as an alternate `FillSource` rather than blending it into the water
count. Keep it visually distinct (e.g. a separate menu item or a toggle) so
nobody mistakes "60% of my rate limit" for "60 glasses."

## Milestones

**M0 — skeleton.** Xcode project, `LSUIElement`, status item with a static
placeholder glyph. Launches, sits in the menu bar, quits cleanly.

**M1 — scanner.** `TranscriptScanner` over `~/.claude/projects`. Dedup on
`(message.id, requestId)`. Parse defensively by *searching* for a `usage` dict
rather than a fixed key path — the transcript schema has moved between Claude
Code versions and hardcoded paths will break. Acceptance: total token counts
match `python3 prototype/waterline.py --range all --json` exactly on the same
machine.

**M1.5 — lifetime ledger.** Port `prototype/ledger_store.py` and the
`scan_new_events` / `update_ledger_for_roots` functions from
`prototype/waterline.py` directly — this is a solved problem, not a design
exercise. `LifetimeLedger.swift` should own: a Codable struct matching the
JSON shape in `ledger_store.py` (schema string included, so a future format
change can detect and migrate an old ledger instead of silently
misinterpreting it); atomic save via a temp file + rename; and a scan
function with the exact same three properties, all regression-tested in the
Python version and worth re-testing in Swift:

- Re-running with no new data changes nothing (idempotent).
- A partial trailing line (file being actively written) is never counted
  until it's terminated by a newline.
- Deleting or truncating the source file never reduces the running total —
  old counted bytes stay counted; only genuinely new bytes at that path get
  added going forward.

Acceptance: seed a temp directory with the Python prototype's
`fixtures/make_fixtures.py`, run `prototype/waterline.py --range lifetime
--json` and the Swift ledger over the same directory, and diff `tokens_total`
— must match exactly. Then delete a file and truncate another, re-run both,
and confirm neither total moved.

**M2 — model.** Port `water_model.py`, ladder included. Acceptance: a unit test
reproduces `sanity_check.py`'s table to within floating-point noise — the
1.29 mL median prompt (balanced, total), the six presets, the Google boundary
calibration (`calibrate_against_google()` must pass), and these ladder
boundary cases:

| input | must read | menu bar |
|---|---|---|
| 236.5882365 mL | `1 glass` (not `1.0 glasses`) | bare glass, no `×1` |
| 31.999 glasses | `31.9 glasses` | `glass ×31` |
| 32 glasses | `2 jugs` | `jug ×2` |
| 993.2 jugs | `993.2 jugs` | `jug ×993` |

Also assert `128 * flOzML / (8 * flOzML) == 16.0` exactly and
`32 * glass.millilitres == 2 * jug.millilitres` exactly. If either fails, the
constants got rounded somewhere and the boundary will flicker.

**M3 — the icon.** Paste `WaveTuning` from the studio. Implement
`WaterlineIconView` with the clip-and-fill approach the studio uses: build the
vessel `NSBezierPath`, clip to it, fill the wave region beneath the waterline,
draw the meniscus stroke, then stroke the vessel outline on top, then draw the
`×N` to the right of the glyph box.

Two things that will bite:

- **The status item is not a fixed square.** Width is
  `boxPoints + gapPoints + ceil(textWidth)` and it changes every time the count
  gains a digit. Set `statusItem.length` whenever the multiplier changes or the
  glyph gets clipped the first time someone hits three figures. The studio
  exports `statusItemWidth(multiplier:)` for this and shows the live width in
  its readout.
- **The jug's handle is an enclosed loop, decided.** An open-notch alternative
  was prototyped and dropped — the enclosed hole reads better even at 18pt.
  This means the vessel path needs an **even-odd fill rule for both the clip
  and the stroke**, or the loop fills in solid instead of punching through.
  `V.rule` in the studio tracks this per shape (`"nonzero"` for the glass,
  `"evenodd"` for the jug) — pass it to `NSBezierPath.usesEvenOddFillRule`
  and to whatever clips the water fill, not just the stroke.
- **The glass path must be explicitly closed.** `NSBezierPath.close()` (or
  equivalent) after the last point, not just relying on fill — a fill/clip
  implicitly closes an open path, but a stroke only draws the segments it was
  given. Skip the explicit close and the glass renders correctly *filled*
  but is missing its top rim line when stroked — easy to miss since the clip
  looks fine and only the outline is wrong.

Acceptance: screenshot at 1x and 2x next to the studio's "every state, at size"
strip; all eleven states must match, including `×993`.

**M4 — popover.** The ladder reading as the headline with raw volume beneath,
the next-milestone line, the token breakdown
by class, energy in Wh, a 14-day sparkline, and the current preset with its
`L/kWh` figure visible. The uncertainty has to be on screen, not buried.

**M5 — settings.** Preset picker, vessel shape, monochrome
toggle, launch at login, refresh interval, custom log paths.

**M6 — ship.** Notifications on ladder milestones (finished a glass, finished a
jug — `next_milestone()` already generates the text), a `--json` CLI companion
so it composes with Claude Code statuslines, README with the caveats from
`WATER_MATH.md` reproduced prominently, MIT licence, `brew` cask.

## Non-negotiables

- **No network calls in v1.** Not even analytics. Say so in the README.
- **The uncertainty is part of the product.** A preset spread of ~10× is the
  honest answer, and the UI must show it. If someone screenshots this app as
  proof of a fact, the design failed. "Estimated" belongs in the popover.
- **Never present this as Anthropic's figures.** It isn't. Include the same
  not-affiliated disclaimer the reference app carries.
- Don't sum `total_tokens`. Cache reads are 1/50th the energy of output tokens
  and they dominate agentic traffic; flattening the classes makes the number
  wrong by an order of magnitude.

## Handy commands

```bash
# see today's water
python3 prototype/waterline.py --range today

# the lifetime odometer — survives log rotation and deletion
python3 prototype/waterline.py --range lifetime

# 3 weeks, per-day bars, with the honest spread
python3 prototype/waterline.py --range all --by-day --compare-presets

# the exact JSON contract the Swift app should reproduce, lifetime included
python3 prototype/waterline.py --range today --json
python3 prototype/waterline.py --range lifetime --json   # adds a "ledger" block

# validate the math against published figures
python3 prototype/sanity_check.py

# test against synthetic logs instead of your real ones
python3 fixtures/make_fixtures.py fixtures/synthetic
WATERLINE_LOGS=fixtures/synthetic python3 prototype/waterline.py --range all
```
