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
        // legacy_pessimistic's expected value changed (was 3.809947) when its
        // wif moved 4.54 -> 9.90 (UNU-INWEH global-lifecycle figure). unu_us
        // and unu_global are new. All values verified against
        // reference/waterline/prototype/water_model.py's water_ml() for the
        // same token counts/preset constants.
        let cases: [(String, Double)] = [
            ("hyperscale_best", 0.199126),
            ("balanced", 1.290337),
            ("us_fleet", 1.461586),
            ("unu_us", 2.787766),
            ("federal_high", 3.234693),
            ("unu_global", 5.389680),
            ("legacy_pessimistic", 7.367667),
            ("google_calibration", 0.522153),
        ]
        for (key, expected) in cases {
            let ml = WaterModel.waterML(counts, modelClass: "sonnet", preset: Presets.all[key]!)
            #expect(abs(ml - expected) < 0.01, "\(key): got \(ml)")
        }
    }

    @Test("full agentic session matches sanity_check.py's table across all presets")
    func fullAgenticSession() {
        // n_calls: 25 is required here, not optional — this is a multi-call
        // aggregate, and Swift's `calls` default of 0 only behaves like "one
        // call" via WaterModel's max(_, 1) guard. Without it, the attention
        // cross-term would treat the entire ~2M-token pile as one call's
        // context and wildly overshoot (see sanity_check.py's own history).
        let counts = TokenCounts(input: 1_500, cacheWrite5m: 60_000, cacheRead: 2_000_000, output: 40_000, calls: 25)
        // See medianChatPrompt() above for provenance of the new/changed rows.
        let cases: [(String, Double)] = [
            ("hyperscale_best", 183.874240),
            ("balanced", 1191.505075),
            ("us_fleet", 1349.636922),
            ("unu_us", 2574.239360),
            ("federal_high", 2986.934876),
            ("unu_global", 4976.862763),
            ("legacy_pessimistic", 6803.346880),
            ("google_calibration", 482.159118),
        ]
        for (key, expected) in cases {
            let ml = WaterModel.waterML(counts, modelClass: "opus", preset: Presets.all[key]!)
            #expect(abs(ml - expected) < 1.0, "\(key): got \(ml)")
        }
    }

    @Test("balanced preset's litres-per-kWh matches the documented figure")
    func balancedPresetConstant() {
        #expect(abs(Presets.all["balanced"]!.litresPerKwhIT() - 2.916) < 1e-9)
    }

    @Test("UNU-INWEH presets' litres-per-kWh match WATER_MATH.md's presets table")
    func unuPresetConstants() {
        #expect(abs(Presets.all["unu_us"]!.litresPerKwhIT() - 6.30) < 1e-9)
        #expect(abs(Presets.all["unu_global"]!.litresPerKwhIT() - 12.18) < 1e-9)
        #expect(abs(Presets.all["legacy_pessimistic"]!.litresPerKwhIT() - 16.65) < 1e-9)
    }

    @Test("region presets carry the UNU-INWEH per-country grid water intensity")
    func regionPresets() {
        #expect(Presets.all["region_united_states"]!.wif == 5.0)
        #expect(Presets.all["region_brazil"]!.wif == 29.0)
        #expect(Presets.regionOrder.count == 21)

        // "Same tokens, same hardware, a working day of Claude Code" —
        // WATER_MATH.md documents a ~5.6x US-to-Brazil ratio for this exact
        // scenario; reproduced here from the Swift port independently.
        let workingDay = TokenCounts(cacheWrite5m: 2_000_000, cacheRead: 30_000_000, output: 150_000, calls: 400)
        let us = WaterModel.waterML(workingDay, preset: Presets.all["region_united_states"]!)
        let brazil = WaterModel.waterML(workingDay, preset: Presets.all["region_brazil"]!)
        #expect(abs(brazil / us - 5.57) < 0.05, "got \(brazil / us)x")
    }

    @Test("Google boundary calibration: accelerator 0.10 Wh reproduces facility 0.24 Wh / onsite 0.26 mL")
    func googleCalibration() {
        // Port of calibrate_against_google() — if an edit to itOverhead or
        // the google_calibration preset breaks this, the edit is wrong.
        let accelWh = 0.10
        let preset = Presets.all["google_calibration"]!

        let itWh = accelWh * WaterModel.itOverhead
        let facilityWh = itWh * preset.pue
        let onsiteMl = (itWh / 1000.0) * preset.wue * 1000.0

        #expect(abs(facilityWh - 0.24) / 0.24 < 0.02, "facility: got \(facilityWh)")
        #expect(abs(onsiteMl - 0.26) / 0.26 < 0.02, "onsite: got \(onsiteMl)")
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
