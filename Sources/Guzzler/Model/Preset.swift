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
            pue: 1.10, wue: 0.12, wif: 0.30,
            note: "AWS 2025 fleet WUE 0.12 L/kWh; heavy clean-energy PPA matching."
        ),
        "balanced": Preset(
            key: "balanced",
            label: "Balanced (default)",
            pue: 1.20, wue: 0.30, wif: 2.18,
            note: "Microsoft fleet ~0.27–0.30 L/kWh; 2015 US attributional grid water intensity (2.18 L/kWh)."
        ),
        "us_fleet": Preset(
            key: "us_fleet",
            label: "US fleet (measured)",
            pue: 1.35, wue: 0.36, wif: 2.18,
            note: "LBNL measured US aggregate site WUE 0.36 L/kWh (through 2023)."
        ),
        "federal_high": Preset(
            key: "federal_high",
            label: "Federal high estimate",
            pue: 1.50, wue: 0.50, wif: 4.54,
            note: "EESI/federal: 211 Bgal indirect water over 176 TWh in 2023 = 4.54 L/kWh."
        ),
        "legacy_pessimistic": Preset(
            key: "legacy_pessimistic",
            label: "Legacy pessimistic (upper bound)",
            pue: 1.50, wue: 1.80, wif: 4.54,
            note: "Old Green Grid 1.8 L/kWh 'industry average'. Not supported by measured fleet data (LBNL says 0.36). Upper bound only."
        ),
        "google_calibration": Preset(
            key: "google_calibration",
            label: "Google calibration (boundary check)",
            pue: 1.09, wue: 1.18, wif: 0.00,
            note: "Back-solved from Google's 0.26 mL / 0.24 Wh disclosure. WIF is 0 because Google's figure is cooling water only — a boundary calibration, not a Claude estimate."
        ),
    ]

    static let defaultKey = "balanced"

    static var `default`: Preset { all[defaultKey]! }
}
