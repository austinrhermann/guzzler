# Guzzler <img width="90" height="46" alt="Screenshot 2026-08-07 at 4 00 05 PM" src="https://github.com/user-attachments/assets/7ed45785-9906-4472-8019-e2ed6fb0785c" />


A macOS menu bar app that shows your Claude Code token usage as **water
consumed** It took 5.6 gallons to build this.

The validated Python
math model and JSONL/ledger logic this app ports live untouched under
[`reference/waterline/`](reference/waterline/), including the full
derivation and sources in
[`docs/WATER_MATH.md`](reference/waterline/docs/WATER_MATH.md).

## What it does

- Reads Claude Code's local transcripts at `~/.claude/projects/**/*.jsonl` —
  no API key, no login, no network access at all.
- Converts token usage → energy → water through a transparent, sourced,
  tunable chain of multiplications (eight presets plus a per-country
  picker built from a UN University water-footprint report, from
  Google's own boundary calibration up to a legacy pessimistic upper
  bound).
- Shows the running total in the menu bar as a filling glass, handing off
  to a gallon jug at 32 glasses, with a `×N` multiplier for further growth.
- A lifetime ledger (`~/.guzzler/ledger.json`) survives log rotation and
  deletion — it only ever grows, tallying from whenever you first ran the
  app forward.
- Popover shows the ladder reading, token breakdown by class, energy in
  Wh, a 14-day sparkline, and the current preset's L/kWh figure.
- Notifies you when you finish a glass or a jug.
- `--json` CLI companion for scripting or a Claude Code statusline.

## What this is not

This is an **estimate, accurate to roughly an order of magnitude** — not a
measurement.

Full derivation, sources — including
[UNU-INWEH (2026)](https://unu.edu/inweh/collection/environmental-cost-of-AIs-Enrgy-Use-Carbon-water-and-land-footprints),
whose per-country grid data backs the region picker — and the preset
comparison table: [`docs/WATER_MATH.md`](reference/waterline/docs/WATER_MATH.md).

## Install

Download the latest `Guzzler-<version>.zip` from
[Releases](https://github.com/austinrhermann/guzzler/releases), unzip, and
move `Guzzler.app` to `/Applications`. It isn't signed or notarized, so on
first launch **right-click → Open** and confirm the Gatekeeper prompt (a
plain double-click will refuse to open it). The same lack of signing means
milestone notifications can't get authorization and never fire — see
Status below.

**Don't see the icon after launching?** If your menu bar is full, macOS
silently declines to give the status item room to display — the app is
running, but nothing appears, no error, no log line. Free up menu bar
space, or use a menu bar manager like
[Ice](https://github.com/jordanbaird/Ice) or
[Bartender](https://www.macbartender.com) to make room.

Or via Homebrew — this repo doesn't follow the `homebrew-<name>` naming
convention `brew tap user/repo` expects, so tap it by explicit URL first:

```bash
brew tap austinrhermann/guzzler https://github.com/austinrhermann/guzzler
brew install --cask guzzler
```

Or build it yourself — see below.

## Build

Requires the Swift toolchain (Xcode or Command Line Tools) and macOS 13+.

```bash
swift build
swift test
swift run Guzzler          # dev loop — suppresses the Dock icon itself
./scripts/build-app.sh     # produces dist/Guzzler.app
```

## CLI

```bash
Guzzler.app/Contents/MacOS/Guzzler --json                       # lifetime-equivalent "all" scan
Guzzler.app/Contents/MacOS/Guzzler --json --range today
Guzzler.app/Contents/MacOS/Guzzler --json --range lifetime      # reads the persisted ledger
Guzzler.app/Contents/MacOS/Guzzler --json --preset google_calibration
Guzzler.app/Contents/MacOS/Guzzler --json --units imperial
```

`--range` accepts `today`, `session`, `week`, `month`, `all`, `lifetime`.
`--units` accepts `metric` (default; mL/L) or `imperial` (fl oz/gal) — it
only changes `water_display`, not the glass/gallon-jug ladder.

## Status

All of M0–M6 from the original build brief are in: skeleton, JSONL
scanner + lifetime ledger, water/energy math, the hand-drawn wave icon,
popover, settings, milestone notifications, and this CLI. Settings UI,
launch-at-login, and notifications all require running as a real
`.app` bundle (`SMAppService`/`UserNotifications` don't work from a bare
`swift run` binary) — use `./scripts/build-app.sh`. Notifications
additionally need a *real signed* bundle: the released build is only
ad-hoc signed, so `UNUserNotificationCenter` authorization fails
(logged to Console, not surfaced in-app) and milestones never notify.
Signing + notarizing fixes this and also removes the right-click-to-Open
Gatekeeper dance.

`Casks/guzzler.rb` points at this repo's own GitHub releases — see
Install above.
