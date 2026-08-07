import Testing
@testable import Guzzler

@Suite("UsageRange")
struct UsageRangeTests {
    @Test("lifetime has no cutoff")
    func lifetimeHasNoLookback() {
        #expect(UsageRange.lifetime.lookback == nil)
    }

    @Test("lookback values are ordered and in seconds")
    func lookbackOrdering() {
        let ordered: [UsageRange] = [
            .oneHour, .threeHours, .sixHours, .twelveHours,
            .oneDay, .threeDays, .oneWeek, .oneMonth, .fourMonths, .sixMonths, .oneYear,
        ]
        let values = ordered.map { $0.lookback! }
        #expect(values == values.sorted())
        #expect(UsageRange.oneHour.lookback == 3600)
        #expect(UsageRange.oneDay.lookback == 86400)
        #expect(UsageRange.oneWeek.lookback == 7 * 86400)
    }

    @Test("every case has a non-empty label")
    func everyCaseHasLabel() {
        for range in UsageRange.allCases {
            #expect(!range.label.isEmpty)
        }
    }
}
