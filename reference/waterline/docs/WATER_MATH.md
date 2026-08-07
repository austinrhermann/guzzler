# The math

Waterline converts token counts into an estimated water footprint. Nobody
publishes the number we actually want, so this is a chain of four
multiplications. Each link has a public source and a plausible range, and the
code exposes all of them as tunable constants rather than burying them.

```
tokens ──(1)──> IT energy ──(2)──> facility energy ──(3)──> water
         weights &            PUE              WUE (onsite)
         e_base                                WIF (offsite)
```

---

## Link 1 — tokens to IT energy

### The anchor

Empirical measurements put LLM inference at roughly **1×10⁻⁴ to 2×10⁻³ Wh per
output token** depending on model size (Epoch AI, 2025). The midpoint,
**5×10⁻⁴ Wh/output token** (1.8 J), is the anchor.

Independent cross-checks land in the same place:

| Source | Figure |
|---|---|
| Epoch AI (2025), GPT-4o class on H100s | ~0.3 Wh per typical query |
| Google (2025), median Gemini text prompt, full-stack method | 0.24 Wh |
| OpenAI / Altman (2025), average ChatGPT query | 0.34 Wh |
| Cell *Joule* (2026), >200B params on H100 nodes | median 0.31 Wh/query, IQR 0.16–0.60 |

A 500-in / 300-out prompt under this model comes out at **0.200 Wh**, which
sits just under Google's 0.24 and Epoch's 0.3. Close enough to trust, low
enough to stay honest about.

### Token classes are not equal

A cached token and a generated token cost wildly different amounts of compute,
and any tracker that sums `total_tokens` is off by an order of magnitude for
agentic workloads. Waterline weights each class:

| Class | Weight | Why |
|---|---|---|
| input (uncached) | 1.0 | baseline: prefill, compute-bound, batches well |
| cache write (5 min) | 1.25 | prefill plus the write |
| cache write (1 hour) | 2.0 | longer-lived entry |
| cache read | 0.1 | a KV fetch, not a forward pass |
| output | 5.0 | one forward pass per token, memory-bandwidth-bound, poor batching |

Those weights are Anthropic's own **price** ratios. Price is not energy — it
carries margin, scarcity, and strategy. But the physics points the same
direction (prefill parallelises, decode doesn't, a cache hit skips the work
entirely), and pricing is the only public per-class signal that exists. Using
it makes the assumption legible instead of invented.

So: `e_base = 1×10⁻⁴ Wh` per uncached input token, and an output token lands on
the 5×10⁻⁴ Wh anchor by construction.

### Model size

Relative to Sonnet-class: **Haiku 0.35×, Sonnet 1.0×, Opus 3.0×**.

This is the weakest link in the chain and it's labelled as such in the code.
Price ratio would say Opus is 5× Sonnet; active parameter count is almost
certainly a smaller multiple than that, since price includes margin. 3× is a
judgement call. Tune it.

---

## Link 2 — IT energy to facility energy

**PUE** (Power Usage Effectiveness) = total facility energy / IT energy. It
covers cooling, power distribution, lighting, idle capacity.

Hyperscale AI facilities run 1.1–1.2; industry average is closer to 1.5.
Note that Google's full-stack methodology found **nearly half** the energy per
prompt sits outside the accelerator itself — host CPUs, idle capacity, and
overhead — so ignoring PUE is not a rounding error.

---

## Link 3 — energy to water

Two separate taps, and most casual estimates only count the first.

### Onsite: cooling water (WUE)

**WUE** = litres of water consumed per kWh of **IT** energy. Published values:

| Operator / body | WUE (L/kWh) |
|---|---|
| AWS, reported fleet average | 0.19 (down from 0.25) |
| Green Grid / Meta-cited industry average | 1.80 |
| EESI-cited average | 1.90 |
| "strong" performance, per industry commentary | below 0.50 |

### Offsite: the power plants (WIF)

This is the bigger tap and the one people forget. Thermal and hydro generation
evaporate water to produce electricity.

The **US average water intensity for electricity generation was 2.18 L/kWh**
(2015, *npj Clean Water*). The variance underneath that average is enormous —
dry-cooled combined-cycle gas consumes 0.00–0.02 L/kWh while wet-cooled coal
steam consumes 0.53 L/kWh and *withdraws* 132.5 L/kWh — so grid mix and
location dominate. Reservoir evaporation makes hydro surprisingly thirsty.

Applied to **facility** energy (post-PUE), because the grid has to supply the
cooling and overhead too.

### Putting it together

```
water_L = (IT_kWh × WUE) + (IT_kWh × PUE × WIF)
```

---

## Presets

| Preset | PUE | WUE | WIF | L/kWh(IT) |
|---|---|---|---|---|
| Hyperscale, best case | 1.15 | 0.19 | 1.20 | 1.57 |
| **Balanced (default)** | 1.20 | 0.50 | 2.18 | **3.12** |
| Industry average | 1.50 | 1.80 | 2.18 | 5.07 |
| Google-reported (floor) | 1.09 | 0.14 | 0.30 | 0.47 |

The `google_reported` preset is back-solved to reproduce Google's published
0.26 mL per median Gemini prompt. It is a **calibration floor**, not a Claude
estimate — Google's cooling and grid mix are unusually water-light and the
figure was published partly to rebut higher academic estimates.

---

## Sanity check

Same tokens, every preset:

| Scenario | best | **balanced** | industry | google |
|---|---|---|---|---|
| median chat prompt (500/300) | 0.31 | **0.62 mL** | 1.01 | 0.09 |
| long reasoning turn (2k/4k, Opus) | 10.4 | **20.6 mL** | 33.5 | 3.1 |
| one warm Claude Code turn (80k cache read) | 1.97 | **3.90 mL** | 6.35 | 0.59 |
| a full agentic session (2M cache read, 40k out) | 224 | **445 mL** | 725 | 67 |

Published per-prompt figures for comparison: Google 0.26 mL, Altman 0.39 mL,
Mistral's LCA 45 mL for a 400-token response, and Li et al. 10–50 mL for a
GPT-3-era medium response.

Our median prompt at 0.62 mL is **2.4× Google's disclosure** and well below the
academic estimates Google published that disclosure to rebut. Sitting between
the operator's optimistic number and the researchers' pessimistic one is
exactly where an independent estimate should land.

### Per-million-token reference (balanced, Sonnet)

| 1M tokens of… | energy | water |
|---|---|---|
| input | 100 Wh | 312 mL |
| cache write | 125 Wh | 390 mL |
| cache read | 10 Wh | 31 mL |
| output | 500 Wh | 1.56 L |

### What this feels like in practice

A working day of Claude Code — call it 30M cache reads, 2M cache writes, 150k
output — lands around **2 L**. Four water bottles. A moderately heavy 3-week
stretch in testing averaged **1.03 L/day**.

That's the reason the metaphor works: the number is small enough to be
believable and big enough to feel.

---

## What this model does NOT include

Be upfront about all of it in the README:

- **Training.** Amortised training water is excluded entirely. Some LCAs
  include it; this doesn't.
- **Embodied water.** Chip fabrication is water-intensive and invisible here.
  Semiconductor manufacturing is a significant share of a data centre's true
  water footprint.
- **Location and season.** Water in a stressed watershed in August is not the
  same good as water in Michigan in April. A single litre figure flattens
  something that genuinely matters.
- **Withdrawal vs consumption.** These are *consumption* figures (water that
  evaporates and leaves the basin). Withdrawal is far larger and mostly
  returned.
- **Anthropic's actual infrastructure.** Claude serves from multiple clouds and
  regions. None of the per-facility figures are public. The presets bracket a
  plausible range; they are not a measurement.
- **Batching and utilisation**, which swing per-token energy by 8–20× and are
  the single largest source of uncertainty in Link 1.

**The honest headline:** this is accurate to roughly an order of magnitude. The
`--compare-presets` flag exists so that's visible rather than hidden. Anyone
who reports Waterline's output as a fact rather than an estimate has
misunderstood it, and the UI should make that hard to do.

---

## Sources

- Google, *Measuring the environmental impact of delivering AI at Google Scale*
  (arXiv:2508.15734) and the accompanying Cloud blog post — 0.24 Wh / 0.03
  gCO₂e / 0.26 mL per median Gemini text prompt, full-stack methodology.
- Epoch AI (2025) — per-output-token energy range and the ~0.3 Wh GPT-4o-class
  query estimate.
- *Joule* (2026), "Energy use of AI inference, efficiency pathways, and
  test-time scaling" — 0.31 Wh/query median, IQR 0.16–0.60, for frontier-scale
  models; argues common public estimates overstate by 4–20×.
- *npj Clean Water* (2021), "Data centre water consumption" — 2.18 L/kWh US
  average water intensity for electricity generation, plus per-technology
  consumption and withdrawal ranges.
- AWS sustainability reporting — fleet WUE 0.19 L/kWh.
- The Green Grid / Meta / EESI — industry average WUE 1.8–1.9 L/kWh.
- Sam Altman (2025), "The Gentle Singularity" — 0.34 Wh and 0.000085 gal
  (~0.39 mL) per average ChatGPT query.
- Mistral AI life-cycle assessment — 45 mL per 400-token response.
- Li et al. — a 500 mL bottle per ~10–50 medium GPT-3 responses.
