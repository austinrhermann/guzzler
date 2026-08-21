"""
Waterline — token -> water consumption model.

Everything here is an ESTIMATE built from public numbers. Anthropic does not
publish per-token energy or per-datacenter water figures, so this model is a
transparent chain of multiplications, each with a citable source and a
plausible range. Swap presets to see the spread.

    tokens -> accelerator energy (Wh) -> IT energy (Wh) -> facility energy (Wh) -> water (L)

Reports TWO water numbers, always:
  - onsite  (water_ml_onsite):  cooling water only. Comparable to Google /
    Altman / operator WUE disclosures.
  - total   (water_ml_total):   onsite + offsite generation water.
    Comparable to Ren et al. / EESI / academic estimates.

Reporting only the total and comparing it to an onsite disclosure is the
single most common error in this space. Don't do it.

See docs/WATER_MATH.md for the full derivation and sources.
"""

from __future__ import annotations

import math
from dataclasses import asdict, dataclass, field
from typing import Dict

# ---------------------------------------------------------------------------
# Hardware / physical constants
# ---------------------------------------------------------------------------

# H100-class: 700 W package against 3.35 TB/s HBM bandwidth. For a
# bandwidth-bound kernel, whole-GPU power over achieved bandwidth is the right
# accounting. 700 / 3.35e12 = 2.1e-10 J/byte.
HBM_J_PER_BYTE = 2.1e-10

# Off-accelerator tier transfer (PCIe / NVLink / fabric), incl. controller overhead.
LINK_J_PER_BYTE = 1.0e-9

# KV cache bytes per token. Depends entirely on layer count, GQA ratio, head
# dim and KV precision. fp16 + 80 layers + 8 KV heads x 128 dim -> ~320 KB.
# fp8 + aggressive GQA -> ~40 KB. Long-context stacks push hard toward the low
# end precisely because attention cost scales with this number.
# Plausible range: 40_000 - 300_000.
KV_BYTES_PER_TOKEN = 100_000

# Memory residency power while a cache entry is alive.
MEM_W_PER_GB_HOT = 1.00   # HBM / fast tier — where 5-minute entries live
MEM_W_PER_GB_COLD = 0.10  # host DRAM tier — where 1-hour entries get evicted to

CACHE_TTL_SHORT_S = 300
CACHE_TTL_LONG_S = 3600

# ---------------------------------------------------------------------------
# Layer 1: tokens -> accelerator energy
# ---------------------------------------------------------------------------

# Energy for one UNCACHED INPUT token on a Sonnet-class model, ACCELERATOR
# ONLY and marginal, in watt-hours. Anchored so that an *output* token
# (weight 5.0) lands at 5e-4 Wh — the geometric mean (4.47e-4, rounded up) of
# Epoch AI's empirical 1e-4..2e-3 Wh/output-token range. Geometric, not
# arithmetic: the range spans 20x, so the log midpoint is the honest centre.
E_BASE_WH_PER_TOKEN = 1.0e-4

# Relative compute cost of each token class.
#   input          : baseline — prefill, compute-bound, batches well.
#   cache write    : prefill plus a memory write; the write itself is cheap.
#                    Residency (below) is charged separately, once, at write
#                    time — NOT folded into this weight.
#   output         : one forward pass per token, bandwidth-bound, poor
#                     batching. NOTE: MFU reasoning suggests the true
#                     decode:prefill energy ratio may be 10-30x, not 5x. 5.0
#                     is Anthropic's price ratio and is probably a FLOOR.
#                     Raising it means lowering E_BASE to hold the output
#                     anchor, which REDUCES input-heavy estimates.
# Cache read has no flat weight here — see cache_read_wh_per_token() below;
# it's a tier transfer, not a forward pass, and is nearly free.
W_INPUT = 1.0
W_CACHE_WRITE = 1.05
W_OUTPUT = 5.0

# Model size multiplier, relative to Sonnet-class. Deliberately gentler than
# the price ratio (Opus is 5x Sonnet's price but almost certainly not 5x its
# active parameter count — price carries margin and scarcity, not just
# FLOPs). Larger models also need more tensor/pipeline parallelism though,
# which pulls the other way. 4.0 is a judgement call with a defensible range
# of 2-5. This is the weakest link in the whole chain. Tune freely.
MODEL_ENERGY_MULTIPLIER: Dict[str, float] = {
    "haiku": 0.35,
    "sonnet": 1.0,
    "opus": 4.0,
    "unknown": 1.0,
}

# Orthogonal uncertainty axis on Layer 1. Batching and utilisation swing
# per-token energy by 8-20x and are the largest single source of error in
# the whole model. The water presets do NOT capture this — that's what this
# is for.
ENERGY_SCENARIO: Dict[str, float] = {"low": 0.2, "mid": 1.0, "high": 4.0}
DEFAULT_ENERGY_SCENARIO = "mid"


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
# Derived constants — cache read, write residency, and the attention term
# ---------------------------------------------------------------------------


def cache_read_wh_per_token() -> float:
    """A cache read is a tier transfer, not a forward pass. It is nearly free.

    The classic 0.1 price-ratio weight is ~360x this. Price is buying HBM
    *capacity* (an economic cost) and amortised residency — not read energy.
    Residency is charged at write time instead, where it belongs.
    """
    return KV_BYTES_PER_TOKEN * LINK_J_PER_BYTE / 3600.0


def residency_wh_per_token(ttl_s: float, w_per_gb: float) -> float:
    """Memory held alive for the TTL. Charged ONCE, at write.

    Charging per read (as the price ratio does) overcharges a prefix that is
    read 20 times inside one 5-minute window by 20x — exactly the Claude Code
    access pattern, and the largest single error in the previous version of
    this model.
    """
    gb = KV_BYTES_PER_TOKEN / 1e9
    return gb * w_per_gb * (ttl_s / 3600.0)


def k_attn_wh() -> float:
    """Wh per (context token x output token).

    Decode attention reads the whole KV cache once per generated token, and
    — unlike weight reads — this does NOT amortise across the batch, because
    every sequence has its own cache. The cost therefore scales with
    context_length x output_tokens, a cross term that a per-class weight
    model structurally cannot express. At long context this can exceed the
    entire base output-token cost; it's negligible for short prompts, which
    is why it's not double-counted against the Epoch/Google anchors above
    (both short-context).
    """
    return KV_BYTES_PER_TOKEN * HBM_J_PER_BYTE / 3600.0


# ---------------------------------------------------------------------------
# Layer 2: accelerator energy -> IT energy
# ---------------------------------------------------------------------------

# Host CPUs, DRAM, and idle/reserved machine provisioning. This is IT energy,
# NOT facility overhead — PUE's denominator *is* IT energy, so anything
# folded into "IT" sits below the PUE multiplier, not above it.
#
# Derived from Google (arXiv:2508.15734): accelerator-only 0.10 Wh vs
# comprehensive 0.24 Wh for the same median prompt, at a fleet PUE of 1.09.
#   0.24 / 1.09 / 0.10 = 2.20
# This link did not exist in the previous version of this model; its absence
# was a straight 2.2x undercount.
IT_OVERHEAD = 2.20

# ---------------------------------------------------------------------------
# Layer 3 + 4: IT energy -> facility energy -> water
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Preset:
    """A named set of infrastructure assumptions.

    wue : L of onsite cooling water per kWh of *IT* energy (Green Grid
          definition — the denominator is IT equipment energy, not facility
          energy). SITE water only. If a published figure is actually
          "source WUE" it already includes generation water and must not be
          paired with a wif.
    wif : L of offsite (power-generation) water per kWh of *facility*
          electricity.
    """

    key: str
    label: str
    pue: float          # facility energy / IT energy
    wue: float          # L of onsite cooling water per kWh of IT energy
    wif: float           # L of offsite water per kWh of facility electricity
    note: str

    def litres_per_kwh_it(self) -> float:
        """Total water (onsite + offsite) per kWh of IT energy."""
        onsite = self.wue
        offsite = self.pue * self.wif
        return onsite + offsite


# The WIF boundary question, named rather than left as bare literals. Three
# US numbers and one global number, all defensible, none interchangeable —
# see docs/WATER_MATH.md's "Offsite: the power plants (WIF)" section.
WIF_US_OPERATIONAL = 2.18     # npj Clean Water 2021 (2015 data), consumption at generation
WIF_US_FEDERAL = 4.54         # EESI: 211 Bgal indirect / 176 TWh, US data centres, 2023
WIF_US_LIFECYCLE = 5.00       # UNU-INWEH 2026, US — aggregate/lifecycle footprint method
WIF_GLOBAL_LIFECYCLE = 9.90   # UNU-INWEH 2026, global average — same method

PRESETS: Dict[str, Preset] = {
    "hyperscale_best": Preset(
        key="hyperscale_best",
        label="Hyperscale, best case",
        pue=1.10,
        wue=0.12,
        wif=0.30,
        note="AWS 2025 fleet WUE 0.12 L/kWh; heavy clean-energy PPA matching.",
    ),
    "balanced": Preset(
        key="balanced",
        label="Balanced (default)",
        pue=1.20,
        wue=0.30,
        wif=WIF_US_OPERATIONAL,
        note="Microsoft fleet ~0.27-0.30 L/kWh; 2015 US attributional grid "
             "water intensity (2.18 L/kWh). Operational boundary, not "
             "lifecycle — see 'unu_us' for the lifecycle alternative.",
    ),
    "us_fleet": Preset(
        key="us_fleet",
        label="US fleet (measured)",
        pue=1.35,
        wue=0.36,
        wif=WIF_US_OPERATIONAL,
        note="LBNL measured US aggregate site WUE 0.36 L/kWh (through 2023).",
    ),
    "federal_high": Preset(
        key="federal_high",
        label="Federal high estimate",
        pue=1.50,
        wue=0.50,
        wif=WIF_US_FEDERAL,
        note="EESI/federal: 211 Bgal indirect water over 176 TWh in 2023 = "
             "4.54 L/kWh.",
    ),
    "unu_us": Preset(
        key="unu_us",
        label="UNU-INWEH US",
        pue=1.20,
        wue=0.30,
        wif=WIF_US_LIFECYCLE,
        note="UNU-INWEH (2026), 'Environmental Cost of Artificial "
             "Intelligence', US grid water intensity. Lifecycle boundary — "
             "this is the number a UN report will cite at you. See "
             "docs/WATER_MATH.md for the operational-vs-lifecycle tension "
             "with 'balanced'.",
    ),
    "unu_global": Preset(
        key="unu_global",
        label="UNU-INWEH global",
        pue=1.20,
        wue=0.30,
        wif=WIF_GLOBAL_LIFECYCLE,
        note="UNU-INWEH (2026) global average grid water intensity. Every "
             "headline figure in that report is electricity x 9.9 with NO "
             "cooling water included.",
    ),
    "legacy_pessimistic": Preset(
        key="legacy_pessimistic",
        label="Legacy pessimistic (upper bound)",
        pue=1.50,
        wue=1.80,
        wif=WIF_GLOBAL_LIFECYCLE,
        note="Old Green Grid 1.8 L/kWh 'industry average' WUE (NOT "
             "supported by measured fleet data — LBNL says 0.36) layered "
             "with UNU-INWEH's global-lifecycle WIF (9.90, up from the "
             "previous 4.54 federal figure). Upper bound only.",
    ),
    "google_calibration": Preset(
        key="google_calibration",
        label="Google calibration (boundary check)",
        pue=1.09,
        wue=1.18,
        wif=0.00,
        note="Back-solved from Google's 0.26 mL / 0.24 Wh disclosure. wif=0 "
             "because Google's figure is COOLING WATER ONLY. wue=1.18 = "
             "0.26 mL / (0.24/1.09 Wh). A boundary calibration, not a Claude "
             "estimate.",
    ),
}

DEFAULT_PRESET = "balanced"

# ---------------------------------------------------------------------------
# Grid water intensity by location — UNU-INWEH (2026), Fig. 7
# ---------------------------------------------------------------------------
#
# Water footprint of ELECTRICITY GENERATION, L per kWh of grid electricity,
# for the top data-centre host countries. Source: UNU-INWEH, "Environmental
# Cost of Artificial Intelligence: Carbon, Water and Land Footprints" (2026),
# https://unu.edu/inweh/collection/environmental-cost-of-AIs-Enrgy-Use-Carbon-water-and-land-footprints
# — DOI 10.53328/INR26RMA002.
#
# CONSUMPTION, not withdrawal: US thermoelectric *withdrawal* is ~43 L/kWh,
# an order of magnitude above the 5.0 for the US here.
#
# NOTE: the report's own "top 20" country table (reproduced in
# docs/WATER_MATH.md) omits Japan even though it appears in the underlying
# figure/dataset alongside the other 20 — carried here as 21 entries rather
# than silently dropped. Flagged, not reconciled; check the primary source
# if the discrepancy matters for your use.
GRID_WIF: Dict[str, float] = {
    "brazil": 29.0, "canada": 21.0, "switzerland": 21.0, "sweden": 21.0,
    "united_kingdom": 20.0, "germany": 15.0, "italy": 15.0, "japan": 11.0,
    "china": 10.0, "global_average": 9.9, "malaysia": 9.0, "netherlands": 9.0,
    "india": 8.0, "russia": 8.0, "spain": 8.0, "france": 7.0,
    "indonesia": 6.0, "ireland": 6.0, "australia": 6.0,
    "united_states": 5.0, "hong_kong": 3.0,
}


def preset_for_region(region: str, pue: float = 1.20, wue: float = 0.30) -> Preset:
    """Build a preset for a specific grid using the UNU-INWEH country table.

    Same infrastructure assumptions as the 'unu_us'/'unu_global' presets
    (PUE 1.20, onsite WUE 0.30) — only the offsite grid-water term (wif)
    changes per country.
    """
    return Preset(
        key=f"region_{region}",
        label=region.replace("_", " ").title(),
        pue=pue,
        wue=wue,
        wif=GRID_WIF[region],
        note="UNU-INWEH (2026) Fig. 7 — grid water intensity by country.",
    )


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
    # How many API calls this bucket aggregates. Needed to average context
    # length for the attention cross-term below (avg_context = prompt/n +
    # output/n/2). Defaults to 0, NOT 1 — this dataclass is additively
    # aggregated via __add__ (and by waterline.py's ledger), and a default
    # of 1 would silently inflate every aggregate's call count by one every
    # time a fresh zero-valued TokenCounts() is folded in. Code that builds
    # one of these from a single parsed usage event must pass n_calls=1
    # explicitly.
    n_calls: int = 0

    def total(self) -> int:
        return (
            self.input
            + self.cache_write_5m
            + self.cache_write_1h
            + self.cache_read
            + self.output
        )

    def resolved_avg_context(self) -> float:
        """Mean KV depth attended over during decode: prompt length, plus
        half the generated tokens (context grows as you decode), averaged
        over however many calls this bucket represents."""
        n = max(self.n_calls, 1)
        prompt = self.input + self.cache_write_5m + self.cache_write_1h + self.cache_read
        return prompt / n + (self.output / n) / 2.0

    def __add__(self, other: "TokenCounts") -> "TokenCounts":
        return TokenCounts(
            input=self.input + other.input,
            cache_write_5m=self.cache_write_5m + other.cache_write_5m,
            cache_write_1h=self.cache_write_1h + other.cache_write_1h,
            cache_read=self.cache_read + other.cache_read,
            output=self.output + other.output,
            n_calls=self.n_calls + other.n_calls,
        )

    def as_dict(self) -> dict:
        return asdict(self)


def it_energy_wh(counts: TokenCounts, model_class: str = "sonnet",
                  energy_scenario: str = DEFAULT_ENERGY_SCENARIO) -> float:
    """Tokens -> IT-equipment energy in watt-hours.

    Internally: tokens -> accelerator energy (weighted per class, plus the
    attention cross term) -> IT energy (x IT_OVERHEAD). The external
    contract — this returns IT-level Wh — is unchanged from before; the
    accelerator stage is new machinery underneath it.
    """
    mult = MODEL_ENERGY_MULTIPLIER.get(model_class, 1.0) * ENERGY_SCENARIO[energy_scenario]
    e = E_BASE_WH_PER_TOKEN
    res_hot = residency_wh_per_token(CACHE_TTL_SHORT_S, MEM_W_PER_GB_HOT)
    res_cold = residency_wh_per_token(CACHE_TTL_LONG_S, MEM_W_PER_GB_COLD)

    accel_wh = (
        counts.input * W_INPUT * e
        + counts.cache_write_5m * (W_CACHE_WRITE * e + res_hot)
        + counts.cache_write_1h * (W_CACHE_WRITE * e + res_cold)
        + counts.cache_read * cache_read_wh_per_token()
        + counts.output * W_OUTPUT * e
        + counts.resolved_avg_context() * counts.output * k_attn_wh()
    ) * mult

    return accel_wh * IT_OVERHEAD


def water_ml(counts: TokenCounts, model_class: str = "sonnet",
             preset: str | Preset = DEFAULT_PRESET,
             energy_scenario: str = DEFAULT_ENERGY_SCENARIO) -> float:
    """Tokens -> total water consumption (onsite + offsite) in millilitres."""
    p = preset if isinstance(preset, Preset) else PRESETS[preset]
    kwh_it = it_energy_wh(counts, model_class, energy_scenario) / 1000.0
    litres = kwh_it * p.litres_per_kwh_it()
    return litres * 1000.0


def water_breakdown(counts: TokenCounts, model_class: str = "sonnet",
                     preset: str | Preset = DEFAULT_PRESET,
                     energy_scenario: str = DEFAULT_ENERGY_SCENARIO) -> dict:
    """Full audit trail for one bucket of tokens. Useful for the popover UI.

    Reports onsite and total water separately, always — see the module
    docstring. `energy_wh_accel` is the new pre-IT-overhead figure;
    `energy_wh_it`/`energy_wh_facility`/`water_ml_onsite`/`water_ml_offsite`/
    `water_ml_total` keep their existing names and meanings.
    """
    p = preset if isinstance(preset, Preset) else PRESETS[preset]
    mult = MODEL_ENERGY_MULTIPLIER.get(model_class, 1.0) * ENERGY_SCENARIO[energy_scenario]
    e = E_BASE_WH_PER_TOKEN
    res_hot = residency_wh_per_token(CACHE_TTL_SHORT_S, MEM_W_PER_GB_HOT)
    res_cold = residency_wh_per_token(CACHE_TTL_LONG_S, MEM_W_PER_GB_COLD)
    avg_context = counts.resolved_avg_context()

    raw_wh = {
        "input": counts.input * W_INPUT * e,
        "cache_write_5m": counts.cache_write_5m * (W_CACHE_WRITE * e + res_hot),
        "cache_write_1h": counts.cache_write_1h * (W_CACHE_WRITE * e + res_cold),
        "cache_read": counts.cache_read * cache_read_wh_per_token(),
        "output": counts.output * W_OUTPUT * e,
        "attention": avg_context * counts.output * k_attn_wh(),
    }
    tokens_for = {
        "input": counts.input,
        "cache_write_5m": counts.cache_write_5m,
        "cache_write_1h": counts.cache_write_1h,
        "cache_read": counts.cache_read,
        "output": counts.output,
        "attention": counts.output,  # cross-term; no token count of its own
    }

    per_class = {}
    accel_wh = 0.0
    for name, raw in raw_wh.items():
        wh = raw * mult
        accel_wh += wh
        n = tokens_for[name]
        weight = (wh / (n * e * mult)) if n else 0.0
        class_it_wh = wh * IT_OVERHEAD
        per_class[name] = {
            "tokens": n,
            "weight": weight,
            "energy_wh": wh,
            "water_ml": (class_it_wh / 1000.0) * p.litres_per_kwh_it() * 1000.0,
        }

    it_wh = accel_wh * IT_OVERHEAD
    facility_wh = it_wh * p.pue
    kwh_it = it_wh / 1000.0
    onsite_ml = kwh_it * p.wue * 1000.0
    offsite_ml = kwh_it * p.pue * p.wif * 1000.0

    return {
        "preset": p.key,
        "model_class": model_class,
        "energy_scenario": energy_scenario,
        "tokens_total": counts.total(),
        "energy_wh_accel": accel_wh,
        "energy_wh_it": it_wh,
        "energy_wh_facility": facility_wh,
        "water_ml_onsite": onsite_ml,
        "water_ml_offsite": offsite_ml,
        "water_ml_total": onsite_ml + offsite_ml,
        "per_token_class": per_class,
    }


# ---------------------------------------------------------------------------
# Calibration — this must keep passing
# ---------------------------------------------------------------------------


def calibrate_against_google(verbose: bool = False) -> bool:
    """Google published both boundaries for the same median Gemini prompt:
        accelerator-only  : 0.10 Wh, 0.12 mL
        comprehensive     : 0.24 Wh, 0.26 mL   (fleet PUE 1.09)

    Our chain must reproduce the comprehensive figures from the accelerator
    one. If IT_OVERHEAD or the google_calibration preset is edited and this
    breaks, the edit is wrong.
    """
    accel = 0.10
    p = PRESETS["google_calibration"]

    it = accel * IT_OVERHEAD
    facility = it * p.pue
    water_ml_onsite = (it / 1000.0) * p.wue * 1000.0

    ok_e = abs(facility - 0.24) / 0.24 < 0.02
    ok_w = abs(water_ml_onsite - 0.26) / 0.26 < 0.02

    if verbose:
        print(f"  energy : {accel} Wh accel -> {facility:.4f} Wh facility "
              f"(target 0.24)  {'PASS' if ok_e else 'FAIL'}")
        print(f"  water  : -> {water_ml_onsite:.4f} mL onsite "
              f"(target 0.26)  {'PASS' if ok_w else 'FAIL'}")
    return ok_e and ok_w


def crosscheck_against_unu(verbose: bool = False) -> None:
    """UNU-INWEH (2026) per-query energy, at the FACILITY boundary.

    Google's calibration above anchors the chain at the *accelerator*
    boundary. UNU-INWEH's per-query figures are grid draw — they apply a
    grid intensity (9.9 L/kWh global, 422 gCO2e/kWh) directly to these
    watt-hours, which only works if the Wh is metered at the facility. So
    this checks a different end of the chain, using a source that had no
    hand in setting IT_OVERHEAD:

        short text generation   0.047 Wh
        typical LLM response    0.420 Wh
        long LLM response       1.900 Wh
        SOTA LLM range          0.3 to >10 Wh/query

    Unlike calibrate_against_google() this is not a pass/fail gate — one
    band (short replies) disagrees by ~4x, most likely because UNU's figure
    there is explicitly a compact/distilled model, not a Sonnet-class one.
    It prints for inspection rather than asserting.
    """
    bands = [
        ("short reply (300 in / 80 out)",
         TokenCounts(input=300, output=80), 0.047, "short text gen", "sonnet"),
        ("median chat (500 in / 300 out)",
         TokenCounts(input=500, output=300), 0.420, "typical LLM", "sonnet"),
        ("long chat (1k in / 1.5k out)",
         TokenCounts(input=1_000, output=1_500), 1.900, "long LLM", "sonnet"),
    ]
    if verbose:
        print(f"{'scenario':<34} {'ours (Wh fac)':>14} {'UNU':>8}  {'ratio':>6}  label")
        for name, counts, target, label, model_class in bands:
            fac = water_breakdown(counts, model_class=model_class)["energy_wh_facility"]
            print(f"{name:<34} {fac:>14.3f} {target:>8.3f}  {fac/target:>5.2f}x  {label}")
        opus = TokenCounts(input=2_000, output=4_000)
        hi = water_breakdown(opus, model_class="opus")["energy_wh_facility"]
        print(f"\n  Opus 2k/4k reasoning turn: {hi:.1f} Wh facility, vs UNU's "
              f"'>10 Wh' ceiling for SOTA LLMs.")
        print("  Their range surveys chat queries, not extended thinking — but if "
              "MODEL_ENERGY_MULTIPLIER['opus'] is too high, this is the scenario "
              "that would show it first.")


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
        return f"×{m}" if m is not None else ""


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
