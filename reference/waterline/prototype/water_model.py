"""
Waterline — token -> water consumption model.

Everything here is an ESTIMATE built from public numbers. Anthropic does not
publish per-token energy or per-datacenter water figures, so this model is a
transparent chain of four multiplications, each with a citable source and a
plausible range. Swap presets to see the spread.

    tokens -> IT energy (Wh) -> facility energy (Wh) -> water (L)

See docs/WATER_MATH.md for the full derivation and sources.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, asdict
from typing import Dict

# ---------------------------------------------------------------------------
# Layer 1: tokens -> IT energy
# ---------------------------------------------------------------------------

# Energy for one UNCACHED INPUT token on a Sonnet-class model, in watt-hours.
# Anchored so that an output token lands at 5e-4 Wh, the midpoint of Epoch AI's
# empirical 1e-4 .. 2e-3 Wh/output-token range.
E_BASE_WH_PER_TOKEN = 1.0e-4

# Relative compute cost of each token class. Anthropic's own price ratios are
# the best public proxy we have for relative compute: input 1x, 5-min cache
# write 1.25x, 1-hour cache write 2x, cache read 0.1x, output 5x.
#
# The physics roughly agrees: prefill is compute-bound and batches beautifully,
# decode is memory-bandwidth-bound and generates one token per forward pass,
# and a cache read skips the forward pass entirely (it's a KV fetch).
TOKEN_ENERGY_WEIGHTS: Dict[str, float] = {
    "input": 1.0,
    "cache_write_5m": 1.25,
    "cache_write_1h": 2.0,
    "cache_read": 0.1,
    "output": 5.0,
}

# Model size multiplier, relative to Sonnet-class. Deliberately gentler than
# the price ratio (Opus is 5x Sonnet's price but almost certainly not 5x its
# active parameter count — price carries margin and scarcity, not just FLOPs).
# This is the weakest link in the whole chain. Tune freely.
MODEL_ENERGY_MULTIPLIER: Dict[str, float] = {
    "haiku": 0.35,
    "sonnet": 1.0,
    "opus": 3.0,
    "unknown": 1.0,
}


def classify_model(model_id: str | None) -> str:
    """Map a raw model string like 'claude-opus-4-6-20260101' to a size class."""
    if not model_id:
        return "unknown"
    m = model_id.lower()
    for family in ("haiku", "sonnet", "opus"):
        if family in m:
            return family
    return "unknown"


# ---------------------------------------------------------------------------
# Layer 2 + 3: IT energy -> facility energy -> water
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Preset:
    """A named set of infrastructure assumptions."""

    key: str
    label: str
    pue: float          # facility energy / IT energy
    wue: float          # L of onsite cooling water per kWh of IT energy
    wif: float          # L of offsite water per kWh of facility electricity
    note: str

    def litres_per_kwh_it(self) -> float:
        """Total water (onsite + offsite) per kWh of IT energy."""
        onsite = self.wue
        offsite = self.pue * self.wif
        return onsite + offsite


PRESETS: Dict[str, Preset] = {
    # Best-case modern hyperscaler. AWS reported a fleet WUE of 0.19 L/kWh;
    # WIF assumes a cleaner-than-average, low-water grid mix.
    "hyperscale_best": Preset(
        key="hyperscale_best",
        label="Hyperscale, best case",
        pue=1.15,
        wue=0.19,
        wif=1.20,
        note="AWS-reported WUE, efficient PUE, low-water grid mix.",
    ),
    # Default. Plausible for a large AI-serving fleet on a mixed US grid.
    "balanced": Preset(
        key="balanced",
        label="Balanced (default)",
        pue=1.20,
        wue=0.50,
        wif=2.18,
        note="Good-but-not-best cooling; US average water intensity for "
             "electricity generation (2.18 L/kWh).",
    ),
    # Industry-average colo, thirstier grid.
    "industry_average": Preset(
        key="industry_average",
        label="Industry average",
        pue=1.50,
        wue=1.80,
        wif=2.18,
        note="Green Grid / Meta-cited industry average WUE of 1.8 L/kWh.",
    ),
    # Calibrated so a median chat prompt lands on Google's published 0.26 mL
    # figure for Gemini. Useful as a sanity floor, not as a Claude estimate.
    "google_reported": Preset(
        key="google_reported",
        label="Google-reported (calibration floor)",
        pue=1.09,
        wue=0.14,
        wif=0.30,
        note="Back-solved to reproduce Google's 0.26 mL per median Gemini "
             "text prompt. Their grid and cooling are unusually water-light.",
    ),
}

DEFAULT_PRESET = "balanced"


# ---------------------------------------------------------------------------
# The model
# ---------------------------------------------------------------------------


@dataclass
class TokenCounts:
    input: int = 0
    cache_write_5m: int = 0
    cache_write_1h: int = 0
    cache_read: int = 0
    output: int = 0

    def total(self) -> int:
        return (
            self.input
            + self.cache_write_5m
            + self.cache_write_1h
            + self.cache_read
            + self.output
        )

    def __add__(self, other: "TokenCounts") -> "TokenCounts":
        return TokenCounts(
            input=self.input + other.input,
            cache_write_5m=self.cache_write_5m + other.cache_write_5m,
            cache_write_1h=self.cache_write_1h + other.cache_write_1h,
            cache_read=self.cache_read + other.cache_read,
            output=self.output + other.output,
        )

    def as_dict(self) -> dict:
        return asdict(self)


def it_energy_wh(counts: TokenCounts, model_class: str = "sonnet") -> float:
    """Tokens -> IT-equipment energy in watt-hours."""
    mult = MODEL_ENERGY_MULTIPLIER.get(model_class, 1.0)
    weighted = sum(
        getattr(counts, field) * weight
        for field, weight in TOKEN_ENERGY_WEIGHTS.items()
    )
    return weighted * E_BASE_WH_PER_TOKEN * mult


def water_ml(counts: TokenCounts, model_class: str = "sonnet",
             preset: str | Preset = DEFAULT_PRESET) -> float:
    """Tokens -> water consumption in millilitres."""
    p = preset if isinstance(preset, Preset) else PRESETS[preset]
    kwh_it = it_energy_wh(counts, model_class) / 1000.0
    litres = kwh_it * p.litres_per_kwh_it()
    return litres * 1000.0


def water_breakdown(counts: TokenCounts, model_class: str = "sonnet",
                    preset: str | Preset = DEFAULT_PRESET) -> dict:
    """Full audit trail for one bucket of tokens. Useful for the popover UI."""
    p = preset if isinstance(preset, Preset) else PRESETS[preset]
    mult = MODEL_ENERGY_MULTIPLIER.get(model_class, 1.0)

    per_class = {}
    for field, weight in TOKEN_ENERGY_WEIGHTS.items():
        n = getattr(counts, field)
        wh = n * weight * E_BASE_WH_PER_TOKEN * mult
        per_class[field] = {
            "tokens": n,
            "weight": weight,
            "energy_wh": wh,
            "water_ml": (wh / 1000.0) * p.litres_per_kwh_it() * 1000.0,
        }

    wh_it = sum(v["energy_wh"] for v in per_class.values())
    kwh_it = wh_it / 1000.0
    onsite_ml = kwh_it * p.wue * 1000.0
    offsite_ml = kwh_it * p.pue * p.wif * 1000.0

    return {
        "preset": p.key,
        "model_class": model_class,
        "tokens_total": counts.total(),
        "energy_wh_it": wh_it,
        "energy_wh_facility": wh_it * p.pue,
        "water_ml_onsite": onsite_ml,
        "water_ml_offsite": offsite_ml,
        "water_ml_total": onsite_ml + offsite_ml,
        "per_token_class": per_class,
    }


# ---------------------------------------------------------------------------
# The unit ladder — glasses, then gallon jugs, multiplier carries the rest
# ---------------------------------------------------------------------------
#
# Two vessels only. Count glasses; past 32 glasses, switch the glyph to a
# 1-gallon jug and keep counting. The multiplier does the scaling work rather
# than a parade of ever-larger containers.
#
# Exact US customary values, because the ratio has to be exact: 1 fl oz is
# defined as 29.5735295625 mL, so a 128 fl oz gallon is exactly 16 of the
# 8 fl oz glasses. Rounding the constants breaks the boundary — 32 glasses
# stops being precisely 2 jugs and the multiplier flickers between 1 and 2.

FL_OZ_ML = 29.5735295625


@dataclass(frozen=True)
class Unit:
    key: str
    singular: str
    plural: str
    ml: float
    promote_at: int | None  # count of THIS unit at which we hand off upward


LADDER: list[Unit] = [
    # 8 fl oz tumbler. 32 of them is exactly 2 gallons, so the handoff to the
    # jug lands on a whole number and the jug tier opens on x2.
    Unit("glass", "glass", "glasses", 8 * FL_OZ_ML, 32),
    # 1 US gallon jug. Top of the ladder; the multiplier just keeps going.
    Unit("jug", "jug", "jugs", 128 * FL_OZ_ML, None),
]

# Below one glass, counting glasses reads worse than just saying the volume.
SUB_GLASS_FLOOR_ML = LADDER[0].ml

# The multiplier is hidden below this count — a lone vessel already means one.
MULTIPLIER_FLOOR = 2


@dataclass
class UnitReading:
    """A volume expressed on the ladder."""

    unit: Unit | None    # None means we're below one glass
    count: float         # exact count in that unit
    text: str           # "6.3 glasses" — for the popover
    tier: int           # 0 glass, 1 jug, -1 sub-glass
    fraction: float     # progress toward the next whole unit, 0..1

    @property
    def whole(self) -> int:
        """Completed units. This is what the menu bar multiplier shows."""
        return int(self.count)

    @property
    def multiplier(self) -> int | None:
        """
        The 'x N' beside the glyph, or None when the bare vessel says it all.

        Floors rather than rounds: 'x6' should mean six finished glasses, not
        'somewhere near six'.
        """
        if self.unit is None:
            return None
        w = self.whole
        return w if w >= MULTIPLIER_FLOOR else None

    def menu_bar_text(self) -> str:
        """Exactly what sits next to the icon. Empty string means glyph only."""
        m = self.multiplier
        return f"\u00d7{m}" if m is not None else ""


def _fmt_count(count: float, unit: Unit) -> str:
    """
    '1 glass', '6.3 glasses', '993.2 jugs'.

    TRUNCATES to one decimal rather than rounding. Rounding would let the
    headline read "31 glasses" while the menu bar multiplier — which floors —
    showed x30. A tally should never round up past what you've finished.
    The epsilon absorbs float noise so 16.0000001 doesn't display as 15.9.
    """
    truncated = math.floor(count * 10 + 1e-9) / 10
    if truncated == int(truncated):
        n = f"{int(truncated)}"
    else:
        n = f"{truncated:.1f}"
    noun = unit.singular if truncated == 1 else unit.plural
    return f"{n} {noun}"


def water_units(ml: float) -> UnitReading:
    """Express a volume on the glass -> jug ladder."""
    if ml <= 0:
        return UnitReading(None, 0.0, "empty", -1, 0.0)

    if ml < SUB_GLASS_FLOOR_ML:
        frac = ml / LADDER[0].ml
        return UnitReading(None, frac, format_volume(ml), -1, frac)

    chosen, tier = LADDER[-1], len(LADDER) - 1
    for i, unit in enumerate(LADDER):
        if unit.promote_at is not None and ml / unit.ml >= unit.promote_at:
            continue  # too big for this vessel, step up
        chosen, tier = unit, i
        break

    count = ml / chosen.ml
    return UnitReading(
        unit=chosen,
        count=count,
        text=_fmt_count(count, chosen),
        tier=tier,
        fraction=count - int(count),
    )


def next_milestone(ml: float) -> str | None:
    """'How far to the next round number' — for the popover."""
    reading = water_units(ml)

    if reading.tier == -1:
        return f"{format_volume(LADDER[0].ml - ml)} to your first glass"

    unit = reading.unit
    assert unit is not None

    # Approaching a handoff to the bigger vessel?
    if unit.promote_at is not None:
        remaining = unit.promote_at - reading.count
        if remaining <= unit.promote_at * 0.25:
            nxt = LADDER[reading.tier + 1]
            return (f"{_fmt_count(remaining, unit)} to go"
                    f" before it switches to {nxt.plural}")

    target = reading.whole + 1
    to_next = target - reading.count
    if math.floor(to_next * 10 + 1e-9) <= 0:
        return f"about to tip into {target}"
    return f"{_fmt_count(to_next, unit)} to {target}"


def best_comparison(ml: float) -> str:
    """Back-compat alias for the ladder text."""
    return water_units(ml).text


def format_volume(ml: float) -> str:
    """Short display string for the menu bar / popover."""
    if ml < 1:
        return f"{ml:.2f} mL"
    if ml < 1000:
        return f"{ml:.1f} mL"
    if ml < 1_000_000:
        return f"{ml / 1000:.2f} L"
    return f"{ml / 1000:.0f} L"
