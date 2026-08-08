import Testing
@testable import Guzzler

// Expected values hand-derived from reference/waterline/prototype/water_model.py
// and cross-checked against reference/waterline/prototype/sanity_check.py's
// published table.

@Suite("WaterModel")
struct WaterModelTests {
    @Test("median chat prompt matches sanity_check.py's table across all presets")
    func medianChatPrompt() {
        let counts = TokenCounts(input: 500, output: 300)
        let cases: [(String, Double)] = [
            ("hyperscale_best", 0.31),
            ("balanced", 0.62),
            ("industry_average", 1.01),
            ("google_reported", 0.09),
        ]
        for (key, expected) in cases {
            let ml = WaterModel.waterML(counts, modelClass: "sonnet", preset: Presets.all[key]!)
            #expect(abs(ml - expected) < 0.01, "\(key): got \(ml)")
        }
    }

    @Test("full agentic session matches sanity_check.py's table across all presets")
    func fullAgenticSession() {
        let counts = TokenCounts(input: 1_500, cacheWrite5m: 60_000, cacheRead: 2_000_000, output: 40_000)
        let cases: [(String, Double)] = [
            ("hyperscale_best", 224),
            ("balanced", 445),
            ("industry_average", 725),
            ("google_reported", 67),
        ]
        for (key, expected) in cases {
            let ml = WaterModel.waterML(counts, modelClass: "opus", preset: Presets.all[key]!)
            #expect(abs(ml - expected) < 1.0, "\(key): got \(ml)")
        }
    }

    @Test("balanced preset's litres-per-kWh matches the documented figure")
    func balancedPresetConstant() {
        #expect(abs(Presets.all["balanced"]!.litresPerKwhIT() - 3.116) < 1e-9)
    }

    @Test("classifyModel matches substring rules")
    func classify() {
        #expect(WaterModel.classifyModel("claude-opus-4-6-20260101") == "opus")
        #expect(WaterModel.classifyModel("claude-sonnet-4-6-20260101") == "sonnet")
        #expect(WaterModel.classifyModel("claude-haiku-4-5-20251001") == "haiku")
        #expect(WaterModel.classifyModel("something-else") == "unknown")
        #expect(WaterModel.classifyModel(nil) == "unknown")
        #expect(WaterModel.classifyModel("") == "unknown")
    }

    @Test("exact-equality ladder invariants — must be exact, not approximate")
    func ladderInvariants() {
        let glass = WaterLadder.units[0]
        let jug = WaterLadder.units[1]
        #expect(128 * flOzML / (8 * flOzML) == 16.0)
        #expect(32 * glass.ml == 2 * jug.ml)
    }

    @Test("ladder boundary cases", arguments: [
        (1.0, "1 glass", "\u{00d7}1"),
        (31.999, "31.9 glasses", "\u{00d7}31"),
        (32.0, "2 gallon jugs", "\u{00d7}2"),
        (993.2, "993.2 gallon jugs", "\u{00d7}993"),
    ])
    func ladderBoundaries(_ testCase: (multipleOf: Double, text: String, menuBar: String)) {
        let (multiple, expectedText, expectedMenuBar) = testCase
        // 1.0 and 31.999/32.0 are multiples of the glass; 993.2 is a multiple of the jug.
        let ml: Double
        if multiple <= 32.0 {
            ml = multiple * WaterLadder.units[0].ml
        } else {
            ml = multiple * WaterLadder.units[1].ml
        }
        let reading = waterUnits(ml)
        #expect(reading.text == expectedText)
        #expect(reading.menuBarText() == expectedMenuBar)
    }

    @Test("formatVolume boundaries")
    func formatVolumeBoundaries() {
        #expect(formatVolume(0.5) == "0.50 mL")
        #expect(formatVolume(1) == "1.0 mL")
        #expect(formatVolume(999.9) == "999.9 mL")
        #expect(formatVolume(1000) == "1.00 L")
        #expect(formatVolume(999_999) == "1000.00 L")
        #expect(formatVolume(1_000_000) == "1000 L")
    }

    @Test("no multiplier below one whole glass")
    func noMultiplierBelowFloor() {
        let reading = waterUnits(0.5 * WaterLadder.units[0].ml)
        #expect(reading.multiplier == nil)
        #expect(reading.menuBarText() == "")
    }

    @Test("multiplier appears as soon as the first glass is finished")
    func multiplierAtOneWholeUnit() {
        let reading = waterUnits(1.0 * WaterLadder.units[0].ml)
        #expect(reading.multiplier == 1)
        #expect(reading.menuBarText() == "\u{00d7}1")
    }

    @Test("sub-glass volumes report raw mL, not a fractional glass")
    func subGlass() {
        let reading = waterUnits(88.0)
        #expect(reading.unit == nil)
        #expect(reading.tier == -1)
        #expect(reading.text == "88.0 mL")
    }
}
