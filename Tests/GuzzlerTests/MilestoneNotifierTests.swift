import Testing
@testable import Guzzler

@Suite("MilestoneNotifier")
struct MilestoneNotifierTests {
    @Test("fires on the first finished glass")
    func firstGlass() {
        let reading = waterUnits(1.0 * WaterLadder.units[0].ml) // exactly 1 glass
        #expect(MilestoneNotifier.shouldNotify(reading: reading, lastNotifiedTier: 0, lastNotifiedWhole: 0))
    }

    @Test("does not re-fire for the same whole count")
    func noRefire() {
        let reading = waterUnits(6.5 * WaterLadder.units[0].ml) // 6 whole glasses
        #expect(!MilestoneNotifier.shouldNotify(reading: reading, lastNotifiedTier: 0, lastNotifiedWhole: 6))
    }

    @Test("fires again once the whole count increases")
    func firesOnIncrease() {
        let reading = waterUnits(7.2 * WaterLadder.units[0].ml) // 7 whole glasses
        #expect(MilestoneNotifier.shouldNotify(reading: reading, lastNotifiedTier: 0, lastNotifiedWhole: 6))
    }

    @Test("a tier change resets the baseline — a fresh jug's 1 isn't the glass tier's 1")
    func tierChangeResetsBaseline() {
        let reading = waterUnits(2.0 * WaterLadder.units[1].ml) // 2 whole jugs (tier 1)
        // Even though lastNotifiedWhole was 31 (glasses, tier 0), the jug
        // tier's own count (2) exceeds ITS baseline of 0 since the tier differs.
        #expect(MilestoneNotifier.shouldNotify(reading: reading, lastNotifiedTier: 0, lastNotifiedWhole: 31))
    }

    @Test("below one whole unit never fires")
    func belowOneNeverFires() {
        let reading = waterUnits(0.5 * WaterLadder.units[0].ml)
        #expect(!MilestoneNotifier.shouldNotify(reading: reading, lastNotifiedTier: -1, lastNotifiedWhole: 0))
    }
}
