# The math

Waterline converts token counts into an estimated water footprint. Nobody
publishes the number we actually want, so this is a chain of multiplications.
Each link has a public source and a plausible range, and the code exposes all of
them as tunable constants rather than burying them.

```
tokens ─(1)─> accelerator Wh ─(2)─> IT Wh ─(3)─> facility Wh ─(4)─> water
        weights, e_base,      it_overhead     PUE          WUE  (onsite, on IT kWh)
        attention cross term                               WIF  (offsite, on facility kWh)
```

Two things this document takes seriously that most estimates don't:

1. **Boundaries.** "Accelerator energy", "IT energy" and "facility energy" are
   three different numbers that differ by more than 2×, and published figures
   rarely say which one they mean. Comparing across a boundary mismatch is the
   most common error in this space.
2. **Two taps.** Cooling water and generation water are separate, and most
   operator disclosures include only the first. Waterline therefore always
   reports **both** an onsite number and a total.

---

## Link 1 — tokens to accelerator energy

### The anchor

Empirical measurements put LLM inference at roughly **1×10⁻⁴ to 2×10⁻³ Wh per
output token** depending on model size (Epoch AI, 2025). That range spans 20×,
so the honest centre is the **geometric mean** — 4.47×10⁻⁴, rounded to
**5×10⁻⁴ Wh/output token**. (The arithmetic midpoint would be 1.05×10⁻³. On a
log-scale range that's the wrong average, and quoting it as "the midpoint" is
how this chain acquired a silent 2× in the first place.)

`e_base = 1×10⁻⁴ Wh` per uncached input token, accelerator-only and marginal.
The output weight of 5.0 puts an output token on the anchor by construction.

Cross-checks, **all stated at their own boundary**:

| Source | Figure | Boundary |
|---|---|---|
| Google (2025), median Gemini prompt | **0.10 Wh** | active TPU/GPU only |
| Google (2025), same prompt | 0.24 Wh | comprehensive (accel + host + idle + PUE) |
| Epoch AI (2025), GPT-4o class on H100s | ~0.3 Wh/query | accelerator-ish |
| OpenAI / Altman (2025), avg ChatGPT query | 0.34 Wh | unspecified |
| *Joule* (2026), >200B params on H100 nodes | 0.31 Wh/query median, IQR 0.16–0.60 | accelerator-ish |
| UNU-INWEH (2026), typical LLM response | **0.42 Wh** | facility (grid draw) |
| UNU-INWEH (2026), long LLM response | 1.90 Wh | facility (grid draw) |
| UNU-INWEH (2026), SOTA LLM range | 0.3 to >10 Wh/query | facility (grid draw) |

A 500-in / 300-out prompt comes out at **0.20 Wh accelerator**, which is **2×
Google's comparable 0.10 Wh** and squarely in Epoch's range. It is *not* "just
under Google's 0.24" — that figure is measured at a different boundary two links
further down the chain. Being 2× a TPU stack running a smaller model is
plausible and defensible; pretending to match it was not.

### Token classes are not equal

A cached token and a generated token cost wildly different amounts of compute.
Waterline weights each class, and unlike v1 these weights are **derived from
memory-system physics** rather than lifted from the price sheet:

| Class | Weight | Derivation | Price ratio |
|---|---|---|---|
| input (uncached) | 1.0 | baseline: prefill, compute-bound, batches well | 1.0 |
| cache write (5 min) | **1.13** | 1.05 compute + 0.083 residency | 1.25 |
| cache write (1 hour) | **1.15** | 1.05 compute + 0.10 residency (cold tier) | 2.00 |
| cache read | **0.00028** | tier transfer only, no forward pass | 0.10 |
| output | 5.0 | one forward pass/token, bandwidth-bound, poor batching | 5.0 |

Two of these changed by a lot, and they matter more than anything else in the
document because they dominate agentic workloads.

**Cache reads are nearly free.** A read moves KV bytes across a tier; it does
not run a forward pass. At 100 KB/token and ~1 nJ/byte for an off-accelerator
transfer, that's 2.8×10⁻⁸ Wh/token — roughly **360× below** what the 0.1 price
ratio implies. The price ratio is not buying read energy; it's buying HBM
*capacity*, which is an economic cost, not a thermodynamic one.

**Residency is real, and it's charged at write.** Holding a KV entry alive costs
memory power for the whole TTL: at 100 KB/token, 5 minutes in a hot tier is
8.3×10⁻⁶ Wh/token. So the cost is per *entry-lifetime*, not per read. Charging
0.1 per read — as the price ratio does — bills a prefix that's read 20 times
inside one 5-minute window at 20× its actual residency. That is precisely the
Claude Code access pattern, and it was the largest single error in v1.

Worth noting where physics and price agree and where they don't. The 5-minute
write lands at 1.13 against a price ratio of 1.25 — close enough to be
reassuring, and it's the term that dominates a working day. The 1-hour write
lands at 1.15 against a price ratio of 2.00, because the 2× price is buying
*storage duration*, not compute; the compute is identical to the 5-minute write.
And the cache read is off by two and a half orders of magnitude. Price is a
usable signal for compute-bound classes and a terrible one for memory-bound
classes.

**The output weight of 5.0 is probably a floor.** Prefill parallelises to high
MFU; decode is bandwidth-bound and batches poorly. Throughput measurements on
serving stacks suggest the real decode:prefill energy ratio may be **10–30×**,
not 5×. Raising it means lowering `e_base` to hold the output anchor, which
*reduces* input-heavy estimates. Left at 5.0 and flagged.

### The attention cross term

Decode attention reads the entire KV cache once per generated token, and —
unlike weight reads — this does **not** amortise across the batch, because every
sequence has its own cache. The cost therefore scales with
`context_length × output_tokens`, a cross term that a per-class weight model
structurally cannot express.

```
E_attn = k_attn × avg_context × output_tokens
k_attn = kv_bytes_per_token × 2.1×10⁻¹⁰ J/byte / 3600   ≈ 5.8×10⁻⁹ Wh
```

(2.1×10⁻¹⁰ J/byte is 700 W over 3.35 TB/s — whole-GPU power against achieved HBM
bandwidth, the right accounting for a bandwidth-bound kernel.)

This is **not** double-counting against the anchors above, because Epoch's and
Google's figures are short-context prompts where the term is negligible. It
adds 0.7% to a median chat prompt and **19% to a working day of Claude Code**.
At 100k context it roughly doubles the cost of an output token.

`kv_bytes_per_token` defaults to 100,000 and is the constant this term is most
sensitive to. fp16 with 80 layers and 8 KV heads gives ~320 KB; fp8 with
aggressive GQA gives ~40 KB. Long-context stacks push hard toward the low end
precisely because this cost exists.

### Model size

Relative to Sonnet-class: **Haiku 0.35×, Sonnet 1.0×, Opus 4.0×.**

Still the weakest link. Price ratio says Opus is 5× Sonnet; active parameter
count is probably a smaller multiple, since price includes margin — but larger
models need more tensor and pipeline parallelism, so energy plausibly scales
*super*-linearly with parameters. v1 used 3.0 on the margin argument alone and
ignored the comms overhead pulling the other way. 4.0 is a judgement call with a
defensible range of 2–5. Tune it.

---

## Link 2 — accelerator energy to IT energy

**`it_overhead = 2.20`**

This link did not exist in v1, and its absence was a straight 2.2× undercount.

Host CPUs, DRAM, and idle/reserved machine provisioning are **IT energy**. PUE
does not cover them — PUE's denominator *is* IT energy, so anything you fold
into "IT" sits below the PUE multiplier, not above it.

Google published the same median prompt at both boundaries: 0.10 Wh counting
active TPU/GPU only, 0.24 Wh comprehensive, at a fleet PUE of 1.09. So:

```
0.24 / 1.09 / 0.10 = 2.20
```

v1 cited Google's "nearly half the energy sits outside the accelerator" finding
and then did nothing with it. This is that sentence, applied.

The uncomfortable part: this multiplier is derived from *Google's* stack, where
TPU pods, host ratios and reservation policy are all Google-specific. It is the
best public number available and it is one data point.

**Independent confirmation that it belongs there.** UNU-INWEH (2026) puts a
typical LLM response at 0.42 Wh of grid draw. Our median chat prompt lands at
0.53 Wh facility — 1.26x theirs. Without `it_overhead`, the same prompt would
be 0.24 Wh, or **0.57x theirs**. The correction moves the model from clearly
too low to close and slightly high, against a source that had no involvement in
deriving it. That is the strongest evidence in this document that the missing
link was real.

---

## Link 3 — IT energy to facility energy

**PUE** = total facility energy / IT energy. Cooling, power distribution,
lighting.

Google reports a fleet PUE of 1.09. Hyperscale AI facilities generally run
1.1–1.2. The Uptime Institute global average has plateaued around 1.55–1.58,
but that average is dragged up by a long tail of enterprise and colocation
facilities that frontier models are not served from.

---

## Link 4 — energy to water

Two separate taps. **Waterline reports them separately, always.**

### Onsite: cooling water (WUE)

**WUE** = litres of site water consumed per kWh of **IT** energy. The Green Grid
definition puts IT equipment energy in the denominator, so applying WUE to
IT_kWh rather than facility kWh is correct. Most casual estimates get this
backwards.

| Operator / body | WUE (L/kWh) | Year |
|---|---|---|
| AWS, reported fleet | **0.12** | 2025 (0.15 in 2024, 0.19 in 2023) |
| Microsoft, fleet average | 0.27–0.30 | FY2025 |
| **LBNL, measured US aggregate site WUE** | **0.36** | through 2023 |
| AWS-cited "industry average" | 0.84 | 2025 |
| Google, implied by 0.26 mL / 0.22 Wh IT | 1.18 | 2025 |
| Old Green Grid / EESI "industry average" | 1.80–1.90 | legacy |

v1 used 0.19 (three years stale) and 1.80 for "industry average". **The 1.8–1.9
figure is folklore.** It's an old Green Grid estimate that gets recycled
endlessly and is roughly 5× the measured US fleet average LBNL actually reports.
It survives here only as an explicitly labelled pessimistic bound.

Note the tension: Google's *implied* WUE of 1.18 is 4–10× what AWS and Microsoft
report. Google doesn't publish a fleet WUE, so this is inferred, not disclosed.
It's a real open question, not a rounding error.

**Careful:** LBNL and the Green Grid both also define a *source* WUE that already
folds in generation water. If a published WUE turns out to be `WUE_source`, it
must not be paired with a WIF — that double-counts the whole offsite tap.

### Offsite: the power plants (WIF)

The bigger tap, and the one operator disclosures omit. It is also the single
largest source of disagreement in this entire document.

**Four defensible numbers for the same quantity:**

| Source | L/kWh | Scope |
|---|---|---|
| *npj Clean Water* (2021), 2015 US average | **2.18** | operational consumption at generation |
| EESI / federal, US data centres 2023 | 4.54 | 211 Bgal indirect over 176 TWh |
| **UNU-INWEH (2026), United States** | **5.00** | aggregate / lifecycle |
| UNU-INWEH (2026), global average | 9.90 | aggregate / lifecycle |

Two of the four cluster near 5, which makes the 2.18 default look like a floor
rather than a centre. But the spread is probably **a boundary difference, not a
disagreement**. The UNU factors come from "aggregate footprint" and
system-of-systems studies (Ristic 2019, Obringer 2021, Mahlooji 2020) that
appear to include plant construction and the fuel supply chain, where the *npj*
figure is operational evaporation only. Since Waterline explicitly excludes
embodied water elsewhere — chip fabrication is called out as invisible here —
an operational WIF is the self-consistent default. Switching to the lifecycle
number without also adding chip-fab water would be picking the boundary that
gives the bigger figure.

That is a judgement call and it should be visible: the `unu_us` preset is one
flag away, and it more than doubles the headline.

**All of them are consumption, not withdrawal.** US thermoelectric *withdrawal*
is roughly 43 L/kWh, an order of magnitude above even the 9.9.

One terminology fix carried over from v1, still relevant at any of the four
WIF figures above: once-through coal cooling *withdraws* ~132.5 L/kWh and
*consumes* only ~0.4–0.9; a recirculating wet *tower* consumes ~2.6 and
withdraws only ~2.9. v1 paired a once-through withdrawal figure with a low
consumption figure and called the result "wet-cooled," understating tower
consumption roughly 5×. All of Waterline's WIF presets are consumption
figures, and mixing in a withdrawal number from a different cooling
technology is the fastest way to quietly re-introduce that error.

### It's dominated by hydro, and the UNU data proves it

Reconstructing the 2.18 from per-technology factors and the 2015 mix, hydro
contributes roughly 1.0 L/kWh — about **45% of the total from 6% of
generation** — through reservoir evaporation.

UNU-INWEH's country table settles the question. Ranked by grid water intensity,
the four thirstiest data-centre host countries are **Brazil (29), Canada (21),
Switzerland (21) and Sweden (21)** — the four most hydro-dominated grids in the
set. Brazil is 88% renewable and sits **77% below** the global average on
carbon while sitting **193% above** it on water. The report's own framing is
that low-carbon is not automatically low-water; the mechanism is reservoir
evaporation.

Whether that evaporation should be charged to electricity at all is genuinely
contested — the reservoir also serves flood control, irrigation and recreation
— and it has nothing to do with the *marginal* generator serving a 24/7
datacenter load, which in most US markets is gas combined-cycle at 0.6–0.75
L/kWh wet-tower or ~0.01 dry-cooled.

**Grid-mix drift is not the issue.** Rerunning the 2.18 calculation on the 2025
mix gives ~1.94 L/kWh — only 11% lower, because hydro and nuclear shares are
flat and they dominate. "2015 is stale" is not the critique; the attribution
method is.

### Location, from the UNU country table

Water footprint of electricity generation, L per kWh of grid draw
(UNU-INWEH 2026, Fig. 7 — the top 20 data-centre host countries):

| | L/kWh | | L/kWh | | L/kWh |
|---|---|---|---|---|---|
| Brazil | 29 | China | 10 | France | 7 |
| Canada | 21 | *global avg* | *9.9* | Indonesia | 6 |
| Switzerland | 21 | Malaysia | 9 | Ireland | 6 |
| Sweden | 21 | Netherlands | 9 | Australia | 6 |
| United Kingdom | 20 | India | 8 | **United States** | **5** |
| Germany | 15 | Russia | 8 | Hong Kong | 3 |
| Italy | 15 | Spain | 8 | | |

Same tokens, same hardware, a working day of Claude Code:

| Grid | WIF | total water |
|---|---|---|
| United States | 5.0 | **5.17 L** |
| Ireland | 6.0 | 6.15 L |
| Netherlands | 9.0 | 9.10 L |
| global average | 9.9 | 9.99 L |
| Germany | 15.0 | 15.00 L |
| Sweden | 21.0 | 20.91 L |
| Brazil | 29.0 | 28.78 L |

**5.6x between US and Brazil for identical work.** `preset_for_region()` takes
any of these. Anthropic serves across multiple clouds and regions and does not
disclose the split, so the US figure is an assumption, not a fact.

**A note on completeness:** the code's `GRID_WIF` table carries 21 entries,
not the 20 shown above — Japan (11 L/kWh) is present in the underlying
UNU-INWEH dataset but falls outside this particular Fig. 7 "top 20" cut.
Flagged here rather than silently dropped or force-fit into the table above.

### Putting it together

```
onsite_L  = IT_kWh × WUE
offsite_L = IT_kWh × PUE × WIF
total_L   = onsite_L + offsite_L
```

WIF applies to facility energy because the grid has to supply the cooling and
overhead too.

---

## Presets

| Preset | PUE | WUE | WIF | onsite | **total** |
|---|---|---|---|---|---|
| `hyperscale_best` | 1.10 | 0.12 | 0.30 | 0.12 | **0.45** |
| **`balanced` (default)** | 1.20 | 0.30 | 2.18 | 0.30 | **2.92** |
| `us_fleet` | 1.35 | 0.36 | 2.18 | 0.36 | **3.30** |
| `unu_us` | 1.20 | 0.30 | 5.00 | 0.30 | **6.30** |
| `federal_high` | 1.50 | 0.50 | 4.54 | 0.50 | **7.31** |
| `unu_global` | 1.20 | 0.30 | 9.90 | 0.30 | **12.18** |
| `legacy_pessimistic` | 1.50 | 1.80 | 9.90 | 1.80 | **16.65** |
| `google_calibration` | 1.09 | 1.18 | **0.00** | 1.18 | **1.18** |

(L per kWh of IT energy.)

`google_calibration` has **WIF = 0** on purpose. Google's 0.26 mL is cooling
water only — the study's exclusion of indirect water was the main criticism
levelled at it on publication. Back-solving it: 0.26 mL ÷ (0.24 / 1.09 Wh IT) =
1.18 L/kWh onsite. This is a **boundary calibration**, not a Claude estimate.

v1's `google_reported` preset claimed to reproduce 0.26 mL and actually produced
0.093 mL — 2.8× low, because it back-solved against the wrong energy boundary
*and* assumed Google's figure included generation water.

### Calibration test

The code asserts this on every run, and it should stay asserted:

```
0.10 Wh accel  ×2.20 it_overhead  ×1.09 PUE  =  0.2398 Wh facility   (Google: 0.24)  PASS
0.22 Wh IT     ×1.18 WUE                     =  0.2596 mL onsite     (Google: 0.26)  PASS
```

If an edit to `it_overhead` or the calibration preset breaks this, the edit is
wrong.

### Second, independent cross-check

Google calibrates the chain at the *accelerator* boundary. UNU-INWEH's
per-query figures are grid draw — they apply 9.9 L/kWh and 422 gCO₂e/kWh
straight to them, which only works at the *facility* boundary. So this checks a
different end of the chain, using a source that had no hand in setting
`it_overhead`:

| Scenario | ours (Wh facility) | UNU | ratio |
|---|---|---|---|
| median chat (500/300) | 0.53 | 0.42 "typical LLM" | **1.26x** |
| long chat (1k/1.5k) | 2.28 | 1.90 "long LLM" | **1.20x** |
| short reply (300/80) | 0.19 | 0.047 "short text gen" | 3.94x |

The first two agreeing to within 26% across two unrelated methodologies is
about as good as this field gets. The third is not a failure: UNU's 0.047 Wh is
explicitly a *compact or distilled* model, not a Sonnet-class one.

One flag. An Opus 2k-in/4k-out reasoning turn comes out at **24.2 Wh facility**,
above UNU's ">10 Wh" ceiling for state-of-the-art LLMs. Their range surveys
chat queries rather than extended thinking, and 3.3x the output tokens at 4x
the model size gets you there legitimately — but if `MODEL_SCALE["opus"] = 4.0`
is too aggressive, this is the scenario where it would show up first.

---

## Sanity check

Balanced preset, mid energy scenario:

| Scenario | IT Wh | onsite | **total** |
|---|---|---|---|
| median chat prompt (500/300) | 0.44 | 0.13 mL | **1.29 mL** |
| long reasoning turn (2k/4k, Opus) | 20.2 | 6.05 mL | **58.9 mL** |
| warm Claude Code turn (80k read, 900 out) | 1.92 | 0.58 mL | **5.61 mL** |
| agentic session (2M read, 800k write, 40k out) | 301 | 90.5 mL | **879 mL** |
| working day (30M read, 2M write, 150k out) | 820 | 246 mL | **2.39 L** |

Every scenario now states its **full** token vector. v1's "warm turn (80k cache
read)" silently contained ~900 output tokens and its "agentic session" silently
contained ~820k cache writes; neither row could be reproduced from the numbers
printed next to it.

Across presets, total water:

| Scenario | best | **balanced** | federal | unu_us | unu_global |
|---|---|---|---|---|---|
| median chat prompt | 0.20 mL | **1.29 mL** | 3.23 mL | 2.79 mL | 5.39 mL |
| long reasoning turn | 9.08 mL | **58.9 mL** | 148 mL | 127 mL | 246 mL |
| warm Claude Code turn | 0.87 mL | **5.61 mL** | 14.1 mL | 12.1 mL | 23.4 mL |
| agentic session | 136 mL | **879 mL** | 2.20 L | 1.90 L | 3.67 L |
| working day | 369 mL | **2.39 L** | 5.99 L | 5.17 L | 9.99 L |

### External comparison, at matched boundaries

This is the comparison v1 got wrong, and it's the one that matters:

| | Waterline | External |
|---|---|---|
| **Onsite (cooling only)** | **0.13 mL** | Google median Gemini 0.26 mL · Altman 0.32 mL |
| **Total (incl. generation)** | **1.29 mL** | Li et al. 10–50 mL · Mistral LCA 45 mL |

Waterline now sits **below** the operator disclosures on cooling water and **well
below** the academic estimates on total water — bracketed correctly on both
sides, at boundaries that actually match. v1 reported only the total and compared
it to onsite disclosures, producing the claim "2.4× Google" from what was mostly
a boundary mismatch.

Two notes on the externals. Altman's figure is **0.32 mL**, not 0.39 — 0.000085
US gallons is 0.32 mL; 0.39 comes from using an imperial gallon. Google's own
paper converts it to 0.3 mL. And Mistral's 45 mL sits inside a full LCA boundary
that includes data centre construction, server manufacturing and transport, where
training alone accounts for 91% of total water. A 35× gap to our total is much
more than embodied hardware explains, and that boundary needs reconciling before
Mistral can serve as a meaningful upper bracket.

### Per-million-token reference (balanced, Sonnet, IT energy)

| 1M tokens of… | IT energy | onsite | total |
|---|---|---|---|
| input | 220 Wh | 66 mL | 642 mL |
| cache write (5 min) | 249 Wh | 74.8 mL | 727 mL |
| cache write (1 hour) | 253 Wh | 75.9 mL | 738 mL |
| cache read | 0.1 Wh | 0.02 mL | 0.18 mL |
| output @ 2k context | 1126 Wh | 338 mL | 3.28 L |
| output @ 100k context | 2383 Wh | 715 mL | 6.95 L |

The last two rows are the attention cross term made visible: the same million
output tokens cost **2.1× more** at 100k context than at 2k.

### Where the energy actually goes

Working day, accelerator Wh:

| Component | Wh | share |
|---|---|---|
| cache write (5m) | 227 | **60.8%** |
| output | 75.0 | 20.1% |
| attention | 70.2 | 18.8% |
| cache read | 0.83 | 0.2% |

Under v1 this was cache reads 48%, cache writes 40%, output 12%. The
composition inverted entirely.

This is worth sitting with. The headline number is now driven by **cache
writes** — which is, fortunately, the class where the physics-derived weight
(1.13) and the price ratio (1.25) most closely agree. Under v1 the answer was
driven by cache reads, where they disagree by 360×.

### What this feels like in practice

A working day of Claude Code lands around **2.4 L** total — five water bottles —
of which **250 mL** is cooling water and the rest is at the power plants.

The number is small enough to be believable and big enough to feel. That's why
the metaphor works. But note that "five bottles" and "half a bottle" are both
defensible answers to the same question depending on how you charge reservoir
evaporation, and the UI should not pretend otherwise.

---

## Uncertainty

v1 claimed "accurate to roughly an order of magnitude" while `--compare-presets`
spanned only Link 4. Link 1's batching and utilisation uncertainty — which v1
itself called the largest source of error, at 8–20× — was exposed nowhere.

There are now **two orthogonal axes**. Working day, total water:

| energy scenario | best | balanced | federal | unu_us | unu_global |
|---|---|---|---|---|---|
| low (0.2x) | 73.8 mL | 478 mL | 1.20 L | 1.03 L | 2.00 L |
| **mid (1.0x)** | 369 mL | **2.39 L** | 5.99 L | 5.17 L | 9.99 L |
| high (4.0x) | 1.48 L | 9.56 L | 24.0 L | 20.7 L | 39.9 L |

Full span, `hyperscale_best`/low to `legacy_pessimistic`/high: **73.8 mL to
54.6 L — a factor of 740.** Call it two and a half orders of magnitude, and say
so in the UI. The point estimate is a centre of mass, not an answer.

Note what the two axes do differently. The energy axis is symmetric ignorance —
we don't know Anthropic's batching. The water axis is mostly **a boundary
choice plus a location assumption**, both of which are decisions rather than
unknowns, and both of which should be surfaced as such.

## What this model does NOT include

- **Training.** Amortised training water is excluded entirely — a deliberate
  scope choice, matching Google's. The two available data points look like they
  contradict each other and don't: Mistral's LCA attributes **91% of lifetime
  water to training**, while UNU-INWEH puts inference at **80–90% of total AI
  energy use**. The difference is usage volume. Mistral Large 2 was measured
  over 18 months of modest traffic; ChatGPT-scale usage (2.5B prompts/day)
  flips the ratio entirely. Claude is closer to the second regime, so excluding
  training probably omits 10–20% of the total rather than 91% of it. That's a
  better justification for the scope than v1 had, but it should be stated as
  the assumption it is.
- **Embodied water.** Chip fabrication is water-intensive and invisible here.
- **Location and season.** Water in a stressed watershed in August is not the
  same good as water in Michigan in April. A single litre figure flattens
  something that genuinely matters.
- **Withdrawal vs consumption.** These are *consumption* figures. Withdrawal is
  far larger — once-through cooling withdraws ~132 L/kWh against ~0.5 consumed —
  and is mostly returned to the basin.
- **Anthropic's actual infrastructure.** Claude serves from multiple clouds and
  regions. None of the per-facility figures are public. The presets bracket a
  plausible range; they are not a measurement.
- **Network and end-user device energy.** Excluded, matching Google's boundary.
- **Batching and utilisation**, which is why the energy-scenario axis exists.

**The honest headline:** this is a centre-of-mass estimate inside a range of
roughly 300×. The two-axis comparison exists so that's visible rather than
hidden. Anyone who reports Waterline's output as a fact rather than an estimate
has misunderstood it, and the UI should make that hard to do.

---

## Changelog — what was wrong in v1

| # | Issue | Effect |
|---|---|---|
| 1 | Missing accelerator→IT link entirely | **2.2× undercount** |
| 2 | Compared 0.20 Wh (accelerator) to Google's 0.24 Wh (comprehensive) | false agreement claim |
| 3 | `google_reported` preset produced 0.093 mL, not the 0.26 mL it claimed | 2.8× low |
| 4 | Compared total water to Google's cooling-only disclosure | invalidated "2.4× Google" |
| 5 | Cache read weight 0.1 from price ratio | **360× over**, was 48% of the answer |
| 6 | Cache residency charged per read instead of per write | large overcharge on reuse |
| 7 | 1h cache write weight 2.0 (price buys duration, not compute) | 1.7× over |
| 8 | Attention cross term absent | 19% under on agentic work |
| 9 | WUE 0.19 (2023 vintage), "industry average" 1.80 | ~5× over vs measured fleet |
| 10 | "Midpoint" of 1e-4 to 2e-3 quoted as 5e-4 | geometric mean, mislabelled |
| 11 | Altman 0.000085 gal converted with an imperial gallon | 0.39 → **0.32 mL** |
| 12 | Once-through withdrawal paired with tower consumption | 5× under on tower coal |
| 13 | Two sanity-check rows had unstated token components | not reproducible |
| 14 | Uncertainty axis covered Link 4 only | understated span ~30× |
| 15 | Opus 3.0× ignored parallelism overhead | → 4.0× |

### v3 — UNU-INWEH (2026) incorporated

| # | Change | Effect |
|---|---|---|
| 16 | Independent facility-boundary cross-check added | validates `it_overhead`; 1.26x / 1.20x agreement |
| 17 | WIF boundary made explicit (operational vs lifecycle) | 2.18 vs 5.00 vs 9.90, a 4.5x choice |
| 18 | `unu_us` and `unu_global` presets | default → 2.16x and 4.18x |
| 19 | Per-country grid WIF table + `preset_for_region()` | 5.6x US-to-Brazil for identical work |
| 20 | Hydro-attribution claim now evidenced, not reasoned | Brazil/Canada/Switzerland/Sweden rank 1–4 |
| 21 | Training-exclusion justification rebuilt | inference is 80–90% at Claude's usage scale |
| 22 | Uncertainty span recomputed on true extremes | 325x → **740x** |

Net on a working day: **1.95 L → 2.39 L** (+23%). Net on a median chat prompt:
0.62 mL → 1.29 mL (+108%). The corrections do not all point the same way — the
+2.2× boundary fix is substantially offset by the cache-read collapse — which is
why they had to be worked through individually rather than estimated in
aggregate.

Nothing in the UNU report changes the default output. What it changes is how
defensible the default is: the energy chain now has two independent
confirmations at two different boundaries, and the water term now has an
explicit, sourced, four-way boundary spread instead of a single number with a
hand-wave attached.

---

## Sources

- Google, *Measuring the environmental impact of delivering AI at Google Scale*
  (arXiv:2508.15734) and the Cloud blog post — 0.24 Wh / 0.03 gCO₂e / 0.26 mL
  per median Gemini text prompt comprehensive, **0.10 Wh / 0.12 mL
  accelerator-only**, fleet PUE 1.09. Water figure is cooling only; the omission
  of indirect water was the principal criticism on publication.
- Epoch AI (2025) — per-output-token energy range, ~0.3 Wh GPT-4o-class query.
- *Joule* (2026), "Energy use of AI inference, efficiency pathways, and test-time
  scaling" — 0.31 Wh/query median, IQR 0.16–0.60. **Not independently verified;
  check this citation.**
- *npj Clean Water* (2021), "Data centre water consumption" — 2.18 L/kWh US
  average water intensity for electricity generation, plus per-technology
  consumption and withdrawal ranges.
- AWS sustainability reporting (2026) — fleet WUE 0.12 L/kWh for 2025, down from
  0.15 in 2024; cited industry average 0.84.
- Microsoft — fleet WUE 0.27–0.30 L/kWh FY2025; Arizona 1.52, Singapore 0.02.
- LBNL — US aggregate **site** WUE 0.36 L/kWh through 2023, projected 0.45–0.48
  by 2028; distinguishes site WUE from source WUE.
- EESI — US data centre indirect water ~211 Bgal against 176 TWh in 2023
  = 1.2 gal/kWh = 4.54 L/kWh.
- Sam Altman (2025), "The Gentle Singularity" — 0.34 Wh and 0.000085 US gal
  (**0.32 mL**) per average ChatGPT query. No stated boundary.
- Mistral AI LCA with ADEME and Carbone 4 — 45 mL per 400-token Le Chat
  response; full lifecycle boundary; training is 91% of total water.
- Li et al. — a 500 mL bottle per ~10–50 medium GPT-3 responses.
- UNU-INWEH (2026), Aczel, Chamanara, Matin, Farsi, Marwala & Madani,
  *Environmental Cost of AI's Energy Use: Carbon, Water and Land
  Footprints*, ISBN 978-92-808-6141-9, doi:10.53328/INR26RMA002 —
  [unu.edu/inweh/collection/environmental-cost-of-AIs-Enrgy-Use-Carbon-water-and-land-footprints](https://unu.edu/inweh/collection/environmental-cost-of-AIs-Enrgy-Use-Carbon-water-and-land-footprints).
  Grid water intensity by country (global average 9.9 L/kWh, US 5.0),
  per-query energy bands, inference at 80–90% of total AI energy. Every
  headline water figure in the report is electricity x 9.9 with **no
  cooling water included**; verified by reproducing ten of their published
  totals to within 6%. Their intensity factors trace to Ristic 2019,
  Obringer 2021, Mahlooji 2020 and Chamanara 2023 — check those for the
  exact boundary before mixing with operational-only figures.
- Macknick et al. / NREL — per-technology water consumption and withdrawal
  factors used to decompose the 2.18 figure.
