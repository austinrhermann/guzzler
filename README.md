# Guzzler

A macOS menu bar app that shows Claude Code token usage as water consumed.

Formerly an internal prototype called "Waterline" — the validated Python
math model and JSONL/ledger logic this app ports live untouched under
[`reference/waterline/`](reference/waterline/), including the derivation and
sources in [`docs/WATER_MATH.md`](reference/waterline/docs/WATER_MATH.md).

## Status

M0–M2 done: app skeleton, JSONL transcript scanner + lifetime ledger, and the
water/energy math model, all ported to Swift with tests. No custom icon
rendering yet — the menu bar shows a placeholder glyph.

## Build

```bash
swift build
swift test
swift run Guzzler          # dev loop — suppresses the Dock icon itself
./scripts/build-app.sh     # produces dist/Guzzler.app
```

Not affiliated with, endorsed by, or sponsored by Anthropic. Claude is a
trademark of Anthropic PBC.
