import Foundation
import Testing
@testable import Guzzler

@Suite("TranscriptScanner")
struct TranscriptScannerTests {
    @Test("parses a well-formed assistant usage line")
    func parsesUsageLine() {
        let line = """
        {"type":"assistant","uuid":"u1","timestamp":"2026-08-03T15:50:44.251Z","requestId":"req_abc","message":{"id":"msg_1","model":"claude-sonnet-4-6","usage":{"input_tokens":10,"cache_creation_input_tokens":20,"cache_creation":{"ephemeral_1h_input_tokens":30},"cache_read_input_tokens":40,"output_tokens":50}}}
        """
        let event = TranscriptScanner.parseLine(line, project: "test-project")
        #expect(event != nil)
        #expect(event?.counts == TokenCounts(input: 10, cacheWrite5m: 20, cacheWrite1h: 30, cacheRead: 40, output: 50, calls: 1))
        #expect(event?.modelClass == "sonnet")
        #expect(event?.dedupKey == "msg_1|req_abc")
        #expect(event?.project == "test-project")
    }

    @Test("timestamp with no fractional seconds still parses")
    func parsesPlainTimestamp() {
        let line = """
        {"type":"assistant","id":"m1","requestId":"r1","timestamp":"2026-08-03T15:50:44Z","model":"claude-opus-4-6","usage":{"input_tokens":1,"output_tokens":1}}
        """
        #expect(TranscriptScanner.parseLine(line, project: "p") != nil)
    }

    @Test("a user message with no usage block is skipped")
    func skipsUserMessage() {
        let line = """
        {"type":"user","timestamp":"2026-08-03T15:50:44.000Z","message":{"role":"user","content":"fix the easing bug"}}
        """
        #expect(TranscriptScanner.parseLine(line, project: "p") == nil)
    }

    @Test("blank, malformed, and non-object lines are rejected without crashing")
    func rejectsMalformedLines() {
        #expect(TranscriptScanner.parseLine("", project: "p") == nil)
        #expect(TranscriptScanner.parseLine("   ", project: "p") == nil)
        #expect(TranscriptScanner.parseLine("not json at all", project: "p") == nil)
        #expect(TranscriptScanner.parseLine("{\"usage\": this is not valid json", project: "p") == nil)
        #expect(TranscriptScanner.parseLine("[1,2,3]", project: "p") == nil)
    }

    @Test("an all-zero usage block is rejected (real shape sampled from local logs)")
    func rejectsAllZeroUsage() {
        let line = """
        {"timestamp":"2026-08-03T15:50:44.000Z","id":"m1","requestId":"r1","message":{"usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
        """
        #expect(TranscriptScanner.parseLine(line, project: "p") == nil)
    }

    @Test("a usage dict missing both input_tokens and output_tokens is not treated as usage")
    func rejectsNonQualifyingUsageDict() {
        let line = """
        {"timestamp":"2026-08-03T15:50:44.000Z","id":"m1","decoy":{"usage":{"foo":1}},"real":{"usage":{"input_tokens":5,"output_tokens":5}}}
        """
        let event = TranscriptScanner.parseLine(line, project: "p")
        #expect(event != nil)
        #expect(event?.counts.total() == 10)
    }

    @Test("dedup key is empty-pipe when both message id and request id are absent")
    func dedupKeyWhenIdsAbsent() {
        let line = """
        {"timestamp":"2026-08-03T15:50:44.000Z","usage":{"input_tokens":1,"output_tokens":1}}
        """
        #expect(TranscriptScanner.parseLine(line, project: "p")?.dedupKey == "|")
    }

    @Test("full scan dedups exact-duplicate lines and skips a usage-less line")
    func fullScanDedupsAndSkipsUserLine() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")

        let userLine = #"{"type":"user","timestamp":"2026-08-03T10:00:00.000Z","message":{"role":"user","content":"hi"}}"#
        let usageLine = #"{"timestamp":"2026-08-03T10:00:01.000Z","id":"m1","requestId":"r1","model":"claude-haiku-4-5","usage":{"input_tokens":100,"output_tokens":50}}"#
        try (userLine + "\n" + usageLine + "\n" + usageLine + "\n").write(to: file, atomically: true, encoding: .utf8)

        let events = TranscriptScanner.iterEvents(roots: [dir])
        #expect(events.count == 1)
        #expect(events.first?.counts.total() == 150)
        #expect(events.first?.modelClass == "haiku")
    }

    @Test("incremental scan never counts a partial trailing line")
    func incrementalScanSkipsPartialLine() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")

        let completeLine = #"{"timestamp":"2026-08-03T10:00:00.000Z","id":"m1","requestId":"r1","usage":{"input_tokens":1,"output_tokens":1}}"#
        let partialLine = #"{"timestamp":"2026-08-03T10:00:01.000Z","id":"m2","requestId":"r2","usage":{"input_tokens":2"#

        try (completeLine + "\n" + partialLine).write(to: file, atomically: true, encoding: .utf8)

        let (events1, offset1) = TranscriptScanner.scanNewEvents(path: file, startOffset: 0)
        #expect(events1.count == 1)
        #expect(events1.first?.counts.total() == 2)

        // Re-scanning from offset1 with the file still ending mid-line yields nothing new.
        let (events2, offset2) = TranscriptScanner.scanNewEvents(path: file, startOffset: offset1)
        #expect(events2.isEmpty)
        #expect(offset2 == offset1)

        // Completing the line lets it be picked up whole, exactly once.
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(",\"output_tokens\":3}}\n".utf8))

        let (events3, _) = TranscriptScanner.scanNewEvents(path: file, startOffset: offset2)
        #expect(events3.count == 1)
        #expect(events3.first?.counts.total() == 5)
    }
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}
