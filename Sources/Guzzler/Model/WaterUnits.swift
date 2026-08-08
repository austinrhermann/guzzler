import Foundation

/// Exact US customary fluid-ounce-to-mL constant. Chosen to be exact so
/// ladder ratios/boundaries are exact: a 128 oz gallon is precisely 16 of
/// the 8 oz glasses, and 32 glasses is precisely 2 gallons. Round this and
/// the glass -> jug handoff flickers at the boundary.
let flOzML: Double = 29.5735295625

/// One rung of the unit ladder.
struct WaterUnit: Equatable {
    let key: String
    let singular: String
    let plural: String
    let ml: Double
    /// Count of THIS unit at which we hand off upward, or nil at the top.
    let promoteAt: Int?
}

enum WaterLadder {
    /// Two vessels only: an 8 fl oz glass handing off at 32 glasses to a
    /// 1-gallon jug, with an integer x-N multiplier carrying all further
    /// growth. No buckets, no barrels — this is fixed, don't relitigate it.
    static let units: [WaterUnit] = [
        WaterUnit(key: "glass", singular: "glass", plural: "glasses", ml: 8 * flOzML, promoteAt: 32),
        WaterUnit(key: "jug", singular: "gallon jug", plural: "gallon jugs", ml: 128 * flOzML, promoteAt: nil),
    ]

    /// Below this, don't express as glasses at all — show a raw volume.
    static let subGlassFloorML: Double = units[0].ml

    /// The "xN" badge is shown once a vessel has at least this many whole
    /// units in it — including exactly one, so finishing your first glass
    /// gets its own "x1" confirmation rather than waiting for a second.
    static let multiplierFloor = 1
}

/// A reading of some volume in ladder units.
struct UnitReading: Equatable {
    /// nil means below one glass.
    let unit: WaterUnit?
    /// Exact count in `unit` (or, when `unit` is nil, the fraction of a glass).
    let count: Double
    let text: String
    /// 0 = glass, 1 = jug, -1 = sub-glass.
    let tier: Int
    /// Progress toward the next whole unit, 0..1.
    let fraction: Double

    /// Truncates toward zero — "x6" means six *finished* glasses.
    var whole: Int { Int(count) }

    var multiplier: Int? {
        guard unit != nil else { return nil }
        return whole >= WaterLadder.multiplierFloor ? whole : nil
    }

    func menuBarText() -> String {
        guard let m = multiplier else { return "" }
        return "\u{00d7}\(m)"
    }
}

/// Truncates `count` to one decimal place — never rounds, so the headline
/// can't read "31 glasses" while the floored multiplier says x30. The
/// `1e-9` epsilon absorbs float noise right at a boundary (e.g. a value
/// that's mathematically 16.0 but stored as 15.9999999).
func fmtCount(_ count: Double, _ unit: WaterUnit) -> String {
    let truncated = (count * 10 + 1e-9).rounded(.down) / 10
    let n: String
    if truncated.truncatingRemainder(dividingBy: 1) == 0 {
        n = String(Int(truncated))
    } else {
        n = String(format: "%.1f", truncated)
    }
    let noun = truncated == 1 ? unit.singular : unit.plural
    return "\(n) \(noun)"
}

/// Unlike `fmtCount`, this uses normal rounding, not truncation — it's the
/// one exception in the file. `system` only picks the unit family (mL/L vs
/// fl oz/gal); the tiering logic (two decimals while tiny, one/two while
/// mid-sized, zero once huge) is mirrored across both.
func formatVolume(_ ml: Double, system: MeasurementSystem = .metric) -> String {
    switch system {
    case .metric:
        if ml < 1 { return String(format: "%.2f mL", ml) }
        if ml < 1000 { return String(format: "%.1f mL", ml) }
        if ml < 1_000_000 { return String(format: "%.2f L", ml / 1000) }
        return String(format: "%.0f L", ml / 1000)
    case .imperial:
        let oz = ml / flOzML
        if oz < 1 { return String(format: "%.2f oz", oz) }
        if oz < 128 { return String(format: "%.1f oz", oz) }
        let gal = oz / 128
        if gal < 1000 { return String(format: "%.2f gal", gal) }
        return String(format: "%.0f gal", gal)
    }
}

func waterUnits(_ ml: Double, system: MeasurementSystem = .metric) -> UnitReading {
    if ml <= 0 {
        return UnitReading(unit: nil, count: 0.0, text: "empty", tier: -1, fraction: 0.0)
    }

    let ladder = WaterLadder.units
    if ml < WaterLadder.subGlassFloorML {
        let frac = ml / ladder[0].ml
        return UnitReading(unit: nil, count: frac, text: formatVolume(ml, system: system), tier: -1, fraction: frac)
    }

    var chosen = ladder[ladder.count - 1]
    var tier = ladder.count - 1
    for (i, unit) in ladder.enumerated() {
        if let promoteAt = unit.promoteAt, ml / unit.ml >= Double(promoteAt) {
            continue // too big for this vessel, step up
        }
        chosen = unit
        tier = i
        break
    }

    let count = ml / chosen.ml
    return UnitReading(
        unit: chosen,
        count: count,
        text: fmtCount(count, chosen),
        tier: tier,
        fraction: count - Double(Int(count))
    )
}

/// Human-readable distance to the next milestone (a full vessel, or a
/// promotion to the next tier).
func nextMilestone(_ ml: Double, system: MeasurementSystem = .metric) -> String {
    let reading = waterUnits(ml, system: system)
    if reading.tier == -1 {
        return "\(formatVolume(WaterLadder.units[0].ml - ml, system: system)) to your first glass"
    }

    guard let unit = reading.unit else { return "" }

    if let promoteAt = unit.promoteAt {
        let remaining = Double(promoteAt) - reading.count
        if remaining <= Double(promoteAt) * 0.25 {
            let next = WaterLadder.units[reading.tier + 1]
            return "\(fmtCount(remaining, unit)) to go before it switches to \(next.plural)"
        }
    }

    let target = reading.whole + 1
    let toNext = Double(target) - reading.count
    if (toNext * 10 + 1e-9).rounded(.down) <= 0 {
        return "about to tip into \(target)"
    }
    return "\(fmtCount(toNext, unit)) to \(target)"
}

/// Back-compat alias for the ladder text.
func bestComparison(_ ml: Double) -> String {
    waterUnits(ml).text
}
