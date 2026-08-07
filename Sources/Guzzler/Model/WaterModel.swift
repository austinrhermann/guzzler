import Foundation

/// tokens -> IT energy (Wh) -> facility energy (Wh) -> water (L).
///
/// A transparent chain of four multiplications. Every constant is named,
/// sourced, and tunable — ported verbatim from
/// reference/waterline/prototype/water_model.py. See docs/WATER_MATH.md for
/// the derivation and sources.
enum WaterModel {
    /// Energy for one uncached input token on a Sonnet-class model, in
    /// watt-hours. Anchored so an *output* token (weight 5.0) lands at 5e-4
    /// Wh — the midpoint of Epoch AI's empirical 1e-4..2e-3 Wh/output-token
    /// range.
    static let eBaseWhPerToken: Double = 1.0e-4

    /// Relative compute cost per token class — Anthropic's own price ratios,
    /// used as the best public proxy for relative compute cost (not a direct
    /// energy measurement).
    static let tokenEnergyWeights: [String: Double] = [
        "input": 1.0,
        "cacheWrite5m": 1.25,
        "cacheWrite1h": 2.0,
        "cacheRead": 0.1,
        "output": 5.0,
    ]

    /// Model size multiplier relative to Sonnet-class. Deliberately gentler
    /// than Opus's 5x price ratio, since price != FLOPs (margin/scarcity).
    /// The weakest link in the whole chain.
    static let modelEnergyMultiplier: [String: Double] = [
        "haiku": 0.35,
        "sonnet": 1.0,
        "opus": 3.0,
        "unknown": 1.0,
    ]

    static func classifyModel(_ modelID: String?) -> String {
        guard let modelID, !modelID.isEmpty else { return "unknown" }
        let lower = modelID.lowercased()
        for name in ["haiku", "sonnet", "opus"] {
            if lower.contains(name) { return name }
        }
        return "unknown"
    }

    private static func weightedTokens(_ counts: TokenCounts) -> Double {
        Double(counts.input) * tokenEnergyWeights["input"]!
            + Double(counts.cacheWrite5m) * tokenEnergyWeights["cacheWrite5m"]!
            + Double(counts.cacheWrite1h) * tokenEnergyWeights["cacheWrite1h"]!
            + Double(counts.cacheRead) * tokenEnergyWeights["cacheRead"]!
            + Double(counts.output) * tokenEnergyWeights["output"]!
    }

    static func itEnergyWh(_ counts: TokenCounts, modelClass: String = "sonnet") -> Double {
        let mult = modelEnergyMultiplier[modelClass] ?? 1.0
        return weightedTokens(counts) * eBaseWhPerToken * mult
    }

    static func waterML(_ counts: TokenCounts, modelClass: String = "sonnet", preset: Preset) -> Double {
        let kwhIT = itEnergyWh(counts, modelClass: modelClass) / 1000.0
        let litres = kwhIT * preset.litresPerKwhIT()
        return litres * 1000.0
    }

    static func waterML(_ counts: TokenCounts, modelClass: String = "sonnet", presetKey: String = Presets.defaultKey) -> Double {
        waterML(counts, modelClass: modelClass, preset: Presets.all[presetKey] ?? Presets.default)
    }

    /// Per-token-class breakdown of one class's contribution to energy/water.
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
        let energyWhIT: Double
        let energyWhFacility: Double
        let waterMLOnsite: Double
        let waterMLOffsite: Double
        let waterMLTotal: Double
        let perTokenClass: [String: TokenClassBreakdown]
    }

    static func waterBreakdown(_ counts: TokenCounts, modelClass: String = "sonnet", preset: Preset) -> Breakdown {
        let mult = modelEnergyMultiplier[modelClass] ?? 1.0
        let fields: [(String, Int)] = [
            ("input", counts.input),
            ("cacheWrite5m", counts.cacheWrite5m),
            ("cacheWrite1h", counts.cacheWrite1h),
            ("cacheRead", counts.cacheRead),
            ("output", counts.output),
        ]

        var perClass: [String: TokenClassBreakdown] = [:]
        for (name, n) in fields {
            let weight = tokenEnergyWeights[name]!
            let wh = Double(n) * weight * eBaseWhPerToken * mult
            let waterMl = (wh / 1000.0) * preset.litresPerKwhIT() * 1000.0
            perClass[name] = TokenClassBreakdown(tokens: n, weight: weight, energyWh: wh, waterML: waterMl)
        }

        let whIT = perClass.values.reduce(0.0) { $0 + $1.energyWh }
        let kwhIT = whIT / 1000.0
        let onsiteMl = kwhIT * preset.wue * 1000.0
        let offsiteMl = kwhIT * preset.pue * preset.wif * 1000.0

        return Breakdown(
            presetKey: preset.key,
            modelClass: modelClass,
            tokensTotal: counts.total(),
            energyWhIT: whIT,
            energyWhFacility: whIT * preset.pue,
            waterMLOnsite: onsiteMl,
            waterMLOffsite: offsiteMl,
            waterMLTotal: onsiteMl + offsiteMl,
            perTokenClass: perClass
        )
    }
}
