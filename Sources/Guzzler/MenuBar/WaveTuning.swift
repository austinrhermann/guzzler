import AppKit

/// Which vessel to draw. `.auto` follows the ladder tier (glass below the
/// jug handoff, jug at and above it) — see `shapeForTier`.
enum VesselShape: String, CaseIterable, Codable {
    case auto, glass, jug
}

/// A concrete, resolved shape — never `.auto`.
enum ConcreteVesselShape {
    case glass, jug
}

func shapeForTier(_ tier: Int, preference: VesselShape) -> ConcreteVesselShape {
    switch preference {
    case .glass: return .glass
    case .jug: return .jug
    case .auto: return tier >= 1 ? .jug : .glass
    }
}

/// Tuned constants ported verbatim from
/// reference/waterline/studio/icon-studio.html's `swift()` export. Defaults
/// match the studio's slider defaults — peak-to-peak ~1.44pt on an 18pt
/// glyph, about 8% of glyph height, visible at menu bar size without
/// looking like a washing machine.
enum WaveTuning {
    // geometry, in points
    static let glyphPoints: CGFloat = 18
    static let boxPoints: CGFloat = 20
    static let gapPoints: CGFloat = 2
    static let numberSize: CGFloat = 12

    // surface: two summed sines + a slosh term
    static let ampA: CGFloat = 0.85
    static let waveLenA: CGFloat = 1.35
    static let ampB: CGFloat = 0.45
    static let waveLenB: CGFloat = 2.60
    static let speed: CGFloat = 0.85 // cycles/sec
    static let slosh: CGFloat = 0.35
    static let unitPerPoint: CGFloat = 0.5

    // No daily quota, no thresholds. "fill" is UnitReading.fraction — how far
    // into the CURRENT glass or jug — computed straight from real token usage.
    static let showsMultiplier = true
    static let meniscus = true
    static let halfwayTick = false

    static let waterTop = NSColor(hex: "#6aaef8")
    static let waterBot = NSColor(hex: "#2f7fd4")
    static let monochromeTop = NSColor(hex: "#9a9a9e")
    static let monochromeBot = NSColor(hex: "#5c5c60")
}

/// Height offset of the waterline at normalised x. This is the animation.
/// Ported bit-for-bit from the studio's `surface(xNorm, t, unit)` — the
/// second wave's phase multiplier (1.37), its phase offset (+1.1), and the
/// slosh modulation frequency (0.53) are load-bearing constants, not
/// arbitrary; don't "simplify" them.
func surfaceOffset(xNorm: CGFloat, t: TimeInterval, unit: CGFloat) -> CGFloat {
    let ph = CGFloat(t) * WaveTuning.speed * 2 * .pi
    let a = sin(xNorm * 2 * .pi / WaveTuning.waveLenA + ph)
    let b = sin(xNorm * 2 * .pi / WaveTuning.waveLenB - ph * 1.37 + 1.1)
    let tilt = (xNorm - 0.5) * WaveTuning.slosh * sin(ph * 0.53)
    return (a * WaveTuning.ampA + b * WaveTuning.ampB + tilt) * unit
}

/// The status item is NOT a fixed square — width grows with the digits.
/// Set `statusItem.length` whenever the multiplier changes, or the glyph
/// gets clipped the first time the count reaches three figures.
func statusItemWidth(multiplierText: String) -> CGFloat {
    if multiplierText.isEmpty { return WaveTuning.boxPoints }
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: WaveTuning.numberSize, weight: .medium),
    ]
    let width = (multiplierText as NSString).size(withAttributes: attrs).width
    return WaveTuning.boxPoints + WaveTuning.gapPoints + width.rounded(.up)
}

extension NSColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        if s.count <= 6 { s = String(repeating: "0", count: 6 - s.count) + s }
        let r = CGFloat((value & 0xFF0000) >> 16) / 255.0
        let g = CGFloat((value & 0x00FF00) >> 8) / 255.0
        let b = CGFloat(value & 0x0000FF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}
