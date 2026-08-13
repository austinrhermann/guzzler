import Foundation

/// tokens -> accelerator energy (Wh) -> IT energy (Wh) -> facility energy (Wh) -> water (L).
///
/// A transparent chain of multiplications. Every constant is named,
/// sourced, and tunable — ported verbatim from
/// reference/waterline/prototype/water_model.py. See docs/WATER_MATH.md for
/// the derivation and sources.
enum WaterModel {
    // MARK: - Hardware / physical constants

    /// H100-class: 700 W package against 3.35 TB/s HBM bandwidth. For a
    /// bandwidth-bound kernel, whole-GPU power over achieved bandwidth is
    /// the right accounting. 700 / 3.35e12 = 2.1e-10 J/byte.
    static let hbmJPerByte: Double = 2.1e-10
    /// Off-accelerator tier transfer (PCIe / NVLink / fabric), incl.
    /// controller overhead.
    static let linkJPerByte: Double = 1.0e-9
    /// KV cache bytes per token. fp16 + 80 layers + 8 KV heads x 128 dim ->
    /// ~320 KB; fp8 + aggressive GQA -> ~40 KB. Plausible range 40k-300k.
    static let kvBytesPerToken: Double = 100_000
    /// Memory residency power while a cache entry is alive.
    static let memWPerGBHot: Double = 1.00   // HBM/fast tier — 5-minute entries
    static let memWPerGBCold: Double = 0.10  // host DRAM tier — 1-hour entries
    static let cacheTTLShortS: Double = 300
    static let cacheTTLLongS: Double = 3600

    // MARK: - Layer 1: tokens -> accelerator energy

    /// Energy for one uncached input token on a Sonnet-class model,
    /// accelerator-only and marginal, in watt-hours. Anchored so an
    /// *output* token (weight 5.0) lands at 5e-4 Wh — the geometric mean of
    /// Epoch AI's empirical 1e-4..2e-3 Wh/output-token range.
    static let eBaseWhPerToken: Double = 1.0e-4

    /// Relative compute cost per token class. Cache write is prefill plus a
    /// cheap memory write; residency is charged separately, once, at write
    /// (see `residencyWhPerToken`). Cache read has no flat weight here — see
    /// `cacheReadWhPerToken()`, it's a tier transfer, not a forward pass.
    static let wInput: Double = 1.0
    static let wCacheWrite: Double = 1.05
    static let wOutput: Double = 5.0

    /// Model size multiplier relative to Sonnet-class. Deliberately gentler
    /// than Opus's 5x price ratio, since price != FLOPs (margin/scarcity) —
    /// though larger models also need more tensor/pipeline parallelism,
    /// which pulls the other way. 4.0 is a judgement call, range 2-5. The
    /// weakest link in the whole chain.
    static let modelEnergyMultiplier: [String: Double] = [
        "haiku": 0.35,
        "sonnet": 1.0,
        "opus": 4.0,
        "unknown": 1.0,
    ]

    /// Orthogonal uncertainty axis on Layer 1: batching/utilisation swing
    /// per-token energy 8-20x and are the largest single source of error in
    /// the whole model. Not currently exposed in Settings/CLI — implemented
    /// so it's available for a future UI pass without another model rewrite.
    enum EnergyScenario: String, CaseIterable {
        case low, mid, high

        var multiplier: Double {
            switch self {
            case .low: return 0.2
            case .mid: return 1.0
            case .high: return 4.0
            }
        }
    }

    static func classifyModel(_ modelID: String?) -> String {
        guard let modelID, !modelID.isEmpty else { return "unknown" }
        let lower = modelID.lowercased()
        for name in ["haiku", "sonnet", "opus"] {
            if lower.contains(name) { return name }
        }
        return "unknown"
    }

    // MARK: - Derived constants: cache read, write residency, attention

    /// A cache read is a tier transfer, not a forward pass — nearly free.
    /// The classic 0.1 price-ratio weight is ~360x this; price buys HBM
    /// *capacity*, not read energy.
    static func cacheReadWhPerToken() -> Double {
        kvBytesPerToken * linkJPerByte / 3600.0
    }

    /// Memory held alive for the TTL, charged once at write. Charging per
    /// read instead (as the price ratio does) overcharges a prefix read 20x
    /// inside one 5-minute window by 20x — exactly the Claude Code access
    /// pattern.
    static func residencyWhPerToken(ttlS: Double, wPerGB: Double) -> Double {
        let gb = kvBytesPerToken / 1e9
        return gb * wPerGB * (ttlS / 3600.0)
    }

    /// Wh per (context token x output token). Decode attention re-reads the
    /// whole KV cache once per generated token and does NOT amortise across
    /// the batch (every sequence has its own cache) — a cross term a
    /// per-class weight model can't express. Negligible for short prompts
    /// (not double-counted against the Epoch/Google anchors, which are
    /// short-context); can exceed the entire base output-token cost at long
    /// context.
    static func kAttnWh() -> Double {
        kvBytesPerToken * hbmJPerByte / 3600.0
    }

    // MARK: - Layer 2: accelerator energy -> IT energy

    /// Host CPUs, DRAM, idle/reserved provisioning — IT energy, NOT facility
    /// overhead (PUE's denominator *is* IT energy). Derived from Google
    /// (arXiv:2508.15734): accelerator-only 0.10 Wh vs comprehensive 0.24 Wh
    /// for the same median prompt at fleet PUE 1.09: 0.24/1.09/0.10 = 2.20.
    static let itOverhead: Double = 2.20

    // MARK: - The model

    private static func avgContext(_ counts: TokenCounts) -> Double {
        let n = max(counts.calls, 1)
        let promptTokens = counts.input + counts.cacheWrite5m + counts.cacheWrite1h + counts.cacheRead
        return Double(promptTokens) / Double(n) + Double(counts.output) / Double(n) / 2.0
    }

    /// Per-class accelerator Wh, before the model/energy-scenario scale and
    /// before `itOverhead`. Order matches the popover/CLI breakdown.
    private static func rawAccelWh(_ counts: TokenCounts) -> [(name: String, wh: Double, tokens: Int)] {
        let e = eBaseWhPerToken
        let resHot = residencyWhPerToken(ttlS: cacheTTLShortS, wPerGB: memWPerGBHot)
        let resCold = residencyWhPerToken(ttlS: cacheTTLLongS, wPerGB: memWPerGBCold)
        let context = avgContext(counts)
        return [
            ("input", Double(counts.input) * wInput * e, counts.input),
            ("cacheWrite5m", Double(counts.cacheWrite5m) * (wCacheWrite * e + resHot), counts.cacheWrite5m),
            ("cacheWrite1h", Double(counts.cacheWrite1h) * (wCacheWrite * e + resCold), counts.cacheWrite1h),
            ("cacheRead", Double(counts.cacheRead) * cacheReadWhPerToken(), counts.cacheRead),
            ("output", Double(counts.output) * wOutput * e, counts.output),
            ("attention", context * Double(counts.output) * kAttnWh(), counts.output),
        ]
    }

    /// Tokens -> IT-equipment energy in watt-hours. Internally: tokens ->
    /// accelerator energy (weighted per class, plus the attention cross
    /// term) -> IT energy (x `itOverhead`). External contract unchanged —
    /// still returns IT-level Wh.
    static func itEnergyWh(_ counts: TokenCounts, modelClass: String = "sonnet", energyScenario: EnergyScenario = .mid) -> Double {
        let scale = (modelEnergyMultiplier[modelClass] ?? 1.0) * energyScenario.multiplier
        let accelWh = rawAccelWh(counts).reduce(0.0) { $0 + $1.wh } * scale
        return accelWh * itOverhead
    }

    static func waterML(_ counts: TokenCounts, modelClass: String = "sonnet", preset: Preset, energyScenario: EnergyScenario = .mid) -> Double {
        let kwhIT = itEnergyWh(counts, modelClass: modelClass, energyScenario: energyScenario) / 1000.0
        let litres = kwhIT * preset.litresPerKwhIT()
        return litres * 1000.0
    }

    static func waterML(_ counts: TokenCounts, modelClass: String = "sonnet", presetKey: String = Presets.defaultKey, energyScenario: EnergyScenario = .mid) -> Double {
        waterML(counts, modelClass: modelClass, preset: Presets.all[presetKey] ?? Presets.default, energyScenario: energyScenario)
    }

    /// Per-token-class breakdown of one class's contribution to energy/water.
    /// No current consumer beyond tests reads this beyond existence — the
    /// "attention" pseudo-class has no token count of its own, so `weight`
    /// is a cosmetic placeholder (0) rather than a meaningful per-token rate.
    struct TokenClassBreakdown: Equatable {
        let tokens: Int
        let weight: Double
        let energyWh: Double
        let waterML: Double
    }

    /// Full audit trail for a given usage/preset/model combination.
    struct Breakdown: Equatable {
        let presetKey: String
        let modelClass: String
        let tokensTotal: Int
        /// Pre-`itOverhead` accelerator energy — new in v2, for transparency.
        let energyWhAccel: Double
        let energyWhIT: Double
        let energyWhFacility: Double
        let waterMLOnsite: Double
        let waterMLOffsite: Double
        let waterMLTotal: Double
        let perTokenClass: [String: TokenClassBreakdown]
    }

    static func waterBreakdown(_ counts: TokenCounts, modelClass: String = "sonnet", preset: Preset, energyScenario: EnergyScenario = .mid) -> Breakdown {
        let scale = (modelEnergyMultiplier[modelClass] ?? 1.0) * energyScenario.multiplier
        let e = eBaseWhPerToken

        var perClass: [String: TokenClassBreakdown] = [:]
        var accelWh = 0.0
        for (name, raw, tokens) in rawAccelWh(counts) {
            let wh = raw * scale
            accelWh += wh
            let weight = tokens > 0 ? wh / (Double(tokens) * e * scale) : 0
            let classItWh = wh * itOverhead
            let waterMl = (classItWh / 1000.0) * preset.litresPerKwhIT() * 1000.0
            perClass[name] = TokenClassBreakdown(tokens: tokens, weight: weight, energyWh: wh, waterML: waterMl)
        }

        let itWh = accelWh * itOverhead
        let facilityWh = itWh * preset.pue
        let kwhIT = itWh / 1000.0
        let onsiteMl = kwhIT * preset.wue * 1000.0
        let offsiteMl = kwhIT * preset.pue * preset.wif * 1000.0

        return Breakdown(
            presetKey: preset.key,
            modelClass: modelClass,
            tokensTotal: counts.total(),
            energyWhAccel: accelWh,
            energyWhIT: itWh,
            energyWhFacility: facilityWh,
            waterMLOnsite: onsiteMl,
            waterMLOffsite: offsiteMl,
            waterMLTotal: onsiteMl + offsiteMl,
            perTokenClass: perClass
        )
    }
}
