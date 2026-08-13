import Foundation
import Testing
@testable import Guzzler

@Suite("LifetimeLedger")
struct LifetimeLedgerTests {
    @Test("idempotent re-run: no new bytes changes nothing")
    func idempotentRerun() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")
        try (usageLine(id: "m1", req: "r1", input: 10, output: 20) + "\n").write(to: file, atomically: true, encoding: .utf8)

        let ledgerPath = dir.appendingPathComponent("ledger.json")
        let first = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)
        #expect(first.tokensTotal == 30)
        #expect(first.requests == 1)

        let second = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)
        #expect(second.tokensTotal == 30)
        #expect(second.requests == 1)
    }

    @Test("a partial trailing line is never counted, then picked up whole once completed")
    func partialTrailingLine() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")
        let complete = usageLine(id: "m1", req: "r1", input: 1, output: 1)
        let partial = #"{"timestamp":"2026-08-03T10:00:01.000Z","id":"m2","requestId":"r2","usage":{"input_tokens":9"#
        try (complete + "\n" + partial).write(to: file, atomically: true, encoding: .utf8)

        let ledgerPath = dir.appendingPathComponent("ledger.json")
        let ledger = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)
        #expect(ledger.tokensTotal == 2)
        #expect(ledger.requests == 1)

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(",\"output_tokens\":1}}\n".utf8))
        try handle.close()

        let ledger2 = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)
        #expect(ledger2.tokensTotal == 12)
        #expect(ledger2.requests == 2)
    }

    @Test("deleting the source file never reduces the running total")
    func deletionNeverReducesTotal() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")
        try (usageLine(id: "m1", req: "r1", input: 100, output: 200) + "\n").write(to: file, atomically: true, encoding: .utf8)

        let ledgerPath = dir.appendingPathComponent("ledger.json")
        let before = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)
        #expect(before.tokensTotal == 300)

        try FileManager.default.removeItem(at: file)

        let after = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)
        #expect(after.tokensTotal == 300)
        #expect(after.requests == 1)
    }

    @Test("truncation/rotation rescans from the top without double-counting old bytes")
    func truncationRescansWithoutDoubleCounting() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")
        try (usageLine(id: "m1", req: "r1", input: 100, output: 0) + "\n").write(to: file, atomically: true, encoding: .utf8)

        let ledgerPath = dir.appendingPathComponent("ledger.json")
        let before = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)
        #expect(before.tokensTotal == 100)

        // Truncate and replace with different (shorter) content — simulates rotation.
        try (usageLine(id: "m2", req: "r2", input: 5, output: 0) + "\n").write(to: file, atomically: true, encoding: .utf8)

        let after = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)
        // Old 100 stays counted; the new content's 5 is added on top — never
        // re-added, never dropped.
        #expect(after.tokensTotal == 105)
        #expect(after.requests == 2)
    }

    @Test("dedup applies within one incremental scan batch")
    func dedupWithinSingleBatch() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")
        let line = usageLine(id: "m1", req: "r1", input: 10, output: 0)
        try (line + "\n" + line + "\n").write(to: file, atomically: true, encoding: .utf8)

        let ledgerPath = dir.appendingPathComponent("ledger.json")
        let ledger = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)
        #expect(ledger.requests == 1)
        #expect(ledger.tokensTotal == 10)
    }

    @Test("dedup does not apply across separate incremental scan batches — a known, ported limitation")
    func dedupNotAcrossBatches() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")
        let line = usageLine(id: "m1", req: "r1", input: 10, output: 0)
        try (line + "\n").write(to: file, atomically: true, encoding: .utf8)

        let ledgerPath = dir.appendingPathComponent("ledger.json")
        _ = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)

        // The exact same line, appended in a later, separate scan — dedup is
        // per-batch only, so this is deliberately double-counted, matching
        // the Python reference's real behavior.
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
        try handle.close()

        let ledger2 = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)
        #expect(ledger2.requests == 2)
        #expect(ledger2.tokensTotal == 20)
    }

    @Test("a wrong-schema ledger file falls back to a fresh empty ledger, doesn't throw")
    func wrongSchemaFallsBack() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledgerPath = dir.appendingPathComponent("ledger.json")
        try #"{"schema":"something-else","requests":999}"#.write(to: ledgerPath, atomically: true, encoding: .utf8)

        let loaded = LedgerStore.load(from: ledgerPath)
        #expect(loaded.schema == LifetimeLedger.currentSchema)
        #expect(loaded.requests == 0)
    }

    @Test("an unreadable/missing ledger path falls back to a fresh empty ledger")
    func missingLedgerFallsBack() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = LedgerStore.load(from: dir.appendingPathComponent("does-not-exist.json"))
        #expect(ledger.schema == LifetimeLedger.currentSchema)
        #expect(ledger.tokensTotal == 0)
    }

    @Test("atomic save round-trips every field")
    func atomicSaveRoundTrips() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var ledger = LifetimeLedger.empty()
        ledger.note(event: UsageEvent(
            ts: Date(timeIntervalSince1970: 1_700_000_000),
            modelClass: "sonnet", modelRaw: "claude-sonnet-4-6",
            counts: TokenCounts(input: 1, cacheWrite5m: 2, cacheWrite1h: 3, cacheRead: 4, output: 5),
            project: "p", dedupKey: "a|b"
        ))

        let path = dir.appendingPathComponent("ledger.json")
        try LedgerStore.save(ledger, to: path)
        let reloaded = LedgerStore.load(from: path)

        #expect(reloaded.schema == "guzzler-ledger/v1")
        #expect(reloaded.requests == 1)
        #expect(reloaded.tokensByModel["sonnet"] == TokenCounts(input: 1, cacheWrite5m: 2, cacheWrite1h: 3, cacheRead: 4, output: 5))
        #expect(reloaded.firstEvent == ledger.firstEvent)
        #expect(reloaded.lastEvent == ledger.lastEvent)
    }

    @Test("end-to-end: user-line skip, zero-usage rejection, and all five token classes, via the real ledger path")
    func endToEndThroughLedger() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")

        let userLine = #"{"type":"user","timestamp":"2026-08-03T10:00:00.000Z","message":{"role":"user","content":"hi"}}"#
        let zeroUsage = #"{"timestamp":"2026-08-03T10:00:01.000Z","id":"z1","requestId":"zr1","usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}"#
        let allFive = #"{"timestamp":"2026-08-03T10:00:02.000Z","id":"m1","requestId":"r1","usage":{"input_tokens":1,"cache_creation_input_tokens":2,"cache_creation":{"ephemeral_1h_input_tokens":3},"cache_read_input_tokens":4,"output_tokens":5}}"#

        try [userLine, zeroUsage, allFive].joined(separator: "\n").appending("\n")
            .write(to: file, atomically: true, encoding: .utf8)

        let ledgerPath = dir.appendingPathComponent("ledger.json")
        let ledger = try LifetimeLedgerUpdater.updateLedger(forRoots: [dir], ledgerPath: ledgerPath)

        #expect(ledger.requests == 1)
        #expect(ledger.tokensByModel["unknown"] == TokenCounts(input: 1, cacheWrite5m: 2, cacheWrite1h: 3, cacheRead: 4, output: 5, calls: 1))
    }
}

private func usageLine(id: String, req: String, input: Int, output: Int) -> String {
    #"{"timestamp":"2026-08-03T10:00:00.000Z","id":"\#(id)","requestId":"\#(req)","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}"#
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}
