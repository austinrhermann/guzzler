import Foundation

/// Water/energy assumptions for a class of datacenter. Ported verbatim from
/// reference/waterline/prototype/water_model.py — see docs/WATER_MATH.md for
/// sources and derivation.
struct Preset: Equatable {
    let key: String
    let label: String
    /// Facility energy / IT energy.
    let pue: Double
    /// Litres of onsite cooling water per kWh of IT energy.
    let wue: Double
    /// Litres of offsite (power-generation) water per kWh of facility electricity.
    let wif: Double
    let note: String

    /// Total water (onsite + offsite) per kWh of IT energy.
    func litresPerKwhIT() -> Double {
        let onsite = wue
        let offsite = pue * wif
        return onsite + offsite
    }
}

enum Presets {
    static let all: [String: Preset] = [
        "hyperscale_best": Preset(
            key: "hyperscale_best",
            label: "Hyperscale, best case",
            pue: 1.15, wue: 0.19, wif: 1.20,
            note: "AWS-reported WUE, efficient PUE, low-water grid mix."
        ),
        "balanced": Preset(
            key: "balanced",
            label: "Balanced (default)",
            pue: 1.20, wue: 0.50, wif: 2.18,
            note: "Good-but-not-best cooling; US average water intensity for electricity generation (2.18 L/kWh)."
        ),
        "industry_average": Preset(
            key: "industry_average",
            label: "Industry average",
            pue: 1.50, wue: 1.80, wif: 2.18,
            note: "Green Grid / Meta-cited industry average WUE of 1.8 L/kWh."
        ),
        "google_reported": Preset(
            key: "google_reported",
            label: "Google-reported (calibration floor)",
            pue: 1.09, wue: 0.14, wif: 0.30,
            note: "Back-solved to reproduce Google's 0.26 mL per median Gemini text prompt. Their grid and cooling are unusually water-light."
        ),
    ]

    static let defaultKey = "balanced"

    static var `default`: Preset { all[defaultKey]! }
}
