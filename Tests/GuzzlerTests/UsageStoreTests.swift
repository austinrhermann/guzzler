import Foundation
import Testing
@testable import Guzzler

@Suite("UsageStore")
struct UsageStoreTests {
    @Test("dailyRollups buckets events by local day and fills zero-days")
    func bucketsByDay() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 8, day: 7, hour: 12))!
        let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: now)!

        let lineToday = usageLine(ts: now, id: "m1", req: "r1", input: 10, output: 0)
        let lineTwoDaysAgo = usageLine(ts: twoDaysAgo, id: "m2", req: "r2", input: 5, output: 0)
        try (lineToday + "\n" + lineTwoDaysAgo + "\n").write(to: file, atomically: true, encoding: .utf8)

        let rollups = UsageStore.dailyRollups(roots: [dir], days: 5, now: now, calendar: calendar)
        #expect(rollups.count == 5)
        #expect(rollups.last?.day == "2026-08-07")
        #expect(rollups.last?.totalTokens == 10)
        #expect(rollups[rollups.count - 3].totalTokens == 5) // two days before "now"
        #expect(rollups[0].totalTokens == 0) // oldest day in the window, no data
    }
}

private func usageLine(ts: Date, id: String, req: String, input: Int, output: Int) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let tsString = formatter.string(from: ts)
    return #"{"timestamp":"\#(tsString)","id":"\#(id)","requestId":"\#(req)","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}"#
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}
