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
        "unu_us": Preset(
            key: "unu_us",
            label: "UNU-INWEH US",
            pue: 1.20, wue: 0.30, wif: 5.00,
            note: "UNU-INWEH 2026 US grid intensity. Lifecycle boundary — this is the number a UN report will cite at you."
        ),
        "unu_global": Preset(
            key: "unu_global",
            label: "UNU-INWEH global",
            pue: 1.20, wue: 0.30, wif: 9.90,
            note: "UNU-INWEH 2026 global average. Every headline figure in that report is electricity x 9.9 with NO cooling water included."
        ),
        "legacy_pessimistic": Preset(
            key: "legacy_pessimistic",
            label: "Legacy pessimistic (upper bound)",
            pue: 1.50, wue: 1.80, wif: 9.90,
            note: "Old Green Grid 1.8 L/kWh 'industry average' WUE (not supported by measured fleet data — LBNL says 0.36) layered with UNU-INWEH's global-lifecycle WIF (9.90, up from the previous 4.54 federal figure). Upper bound only."
        ),
        "google_calibration": Preset(
            key: "google_calibration",
            label: "Google calibration (boundary check)",
            pue: 1.09, wue: 1.18, wif: 0.00,
            note: "Back-solved from Google's 0.26 mL / 0.24 Wh disclosure. WIF is 0 because Google's figure is cooling water only — a boundary calibration, not a Claude estimate."
        ),
    ].merging(Presets.regions) { current, _ in current }

    static let defaultKey = "balanced"

    static var `default`: Preset { all[defaultKey]! }

    /// Per-country grid water intensity, UNU-INWEH (2026) Fig. 7 — 21 entries
    /// (the report's own "top 20" table omits Japan even though it's in the
    /// underlying dataset; carried here rather than silently dropped). Same
    /// infrastructure assumptions as `unu_us`/`unu_global` (PUE 1.20, onsite
    /// WUE 0.30) — only the offsite grid-water term (wif) changes per country.
    /// Keyed `region_<slug>` and folded into `all` above so the existing
    /// single-preset machinery (CLI `--preset`, the popover, notifications)
    /// picks these up with no extra plumbing.
    static let gridWIF: [(slug: String, label: String, wif: Double)] = [
        ("brazil", "Brazil", 29.0),
        ("canada", "Canada", 21.0),
        ("switzerland", "Switzerland", 21.0),
        ("sweden", "Sweden", 21.0),
        ("united_kingdom", "United Kingdom", 20.0),
        ("germany", "Germany", 15.0),
        ("italy", "Italy", 15.0),
        ("japan", "Japan", 11.0),
        ("china", "China", 10.0),
        ("global_average", "Global average", 9.9),
        ("malaysia", "Malaysia", 9.0),
        ("netherlands", "Netherlands", 9.0),
        ("india", "India", 8.0),
        ("russia", "Russia", 8.0),
        ("spain", "Spain", 8.0),
        ("france", "France", 7.0),
        ("indonesia", "Indonesia", 6.0),
        ("ireland", "Ireland", 6.0),
        ("australia", "Australia", 6.0),
        ("united_states", "United States", 5.0),
        ("hong_kong", "Hong Kong", 3.0),
    ]

    static let regionKeyPrefix = "region_"

    static let regions: [String: Preset] = Dictionary(
        uniqueKeysWithValues: gridWIF.map { entry in
            let key = regionKeyPrefix + entry.slug
            return (key, Preset(
                key: key,
                label: entry.label,
                pue: 1.20, wue: 0.30, wif: entry.wif,
                note: "UNU-INWEH 2026 Fig. 7 — grid water intensity by country."
            ))
        }
    )

    /// `regions`, ordered by descending grid water intensity — for the
    /// Settings region picker.
    static let regionOrder: [String] = gridWIF.map { regionKeyPrefix + $0.slug }
}
