import Foundation

/// One usage-bearing line from a Claude Code transcript.
struct UsageEvent: Equatable {
    let ts: Date
    let modelClass: String
    let modelRaw: String
    let counts: TokenCounts
    let project: String
    let dedupKey: String
}

enum TranscriptScanner {
    // MARK: - Root discovery

    static let defaultLogRoots: [URL] = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/claude/projects"),
    ]

    /// $GUZZLER_LOGS and `extraRoots` are prepended to, never replace, the
    /// defaults — mirrors the Python CLI's `roots.insert(0, ...)`. Only
    /// existing roots are returned.
    static func logRoots(extraRoots: [URL] = []) -> [URL] {
        var roots: [URL] = []
        if let envPath = ProcessInfo.processInfo.environment["GUZZLER_LOGS"] {
            roots.append(URL(fileURLWithPath: envPath))
        }
        roots.append(contentsOf: extraRoots)
        roots.append(contentsOf: defaultLogRoots)
        return roots.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// All `*.jsonl` files under the given (existing) roots, sorted by path
    /// for determinism — mirrors `.rglob("*.jsonl")` gathered across all
    /// roots then sorted once.
    static func jsonlFiles(under roots: [URL]) -> [URL] {
        var files: [URL] = []
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey]
            ) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                files.append(url)
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    // MARK: - Structural JSON search

    /// Recursively searches for the first dict with a `"usage"` key whose
    /// value is itself a dict containing `input_tokens` or `output_tokens`.
    /// Deliberately structural, not path-based, so it survives the
    /// transcript schema drifting across Claude Code versions. If a
    /// `"usage"` dict at this level doesn't qualify, keeps recursing into
    /// every value here (including that non-qualifying dict) rather than
    /// giving up.
    static func findUsage(_ obj: Any) -> [String: Any]? {
        if let dict = obj as? [String: Any] {
            if let usage = dict["usage"] as? [String: Any],
               usage["input_tokens"] != nil || usage["output_tokens"] != nil {
                return usage
            }
            for value in dict.values {
                if let found = findUsage(value) { return found }
            }
        } else if let array = obj as? [Any] {
            for value in array {
                if let found = findUsage(value) { return found }
            }
        }
        return nil
    }

    /// Recursively searches for the first string value found under any of
    /// the given keys.
    static func findFirst(_ obj: Any, keys: [String]) -> String? {
        if let dict = obj as? [String: Any] {
            for key in keys {
                if let s = dict[key] as? String { return s }
            }
            for value in dict.values {
                if let found = findFirst(value, keys: keys) { return found }
            }
        } else if let array = obj as? [Any] {
            for value in array {
                if let found = findFirst(value, keys: keys) { return found }
            }
        }
        return nil
    }

    // MARK: - Timestamp parsing

    // A single fixed ISO8601DateFormatter configuration is stricter than
    // Python's datetime.fromisoformat: with fractional seconds required, it
    // rejects timestamps with none, and vice versa. Real Claude Code logs use
    // millisecond precision, but fall back to the plain form for safety.
    // Not Sendable, but only ever read after initialization (formatOptions
    // is set once, up front) — safe to share across the concurrency domain.
    nonisolated(unsafe) private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    nonisolated(unsafe) private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseTimestamp(_ raw: String) -> Date? {
        isoFractional.date(from: raw) ?? isoPlain.date(from: raw)
    }

    // MARK: - Token extraction

    private static func intValue(_ any: Any?) -> Int {
        guard let any else { return 0 }
        if let n = any as? NSNumber { return n.intValue }
        if let i = any as? Int { return i }
        if let d = any as? Double { return Int(d) }
        return 0
    }

    private static func tokenCounts(fromUsage usage: [String: Any]) -> TokenCounts {
        var cacheWrite1h = 0
        if let cacheCreation = usage["cache_creation"] as? [String: Any] {
            cacheWrite1h = intValue(cacheCreation["ephemeral_1h_input_tokens"])
        }
        return TokenCounts(
            input: intValue(usage["input_tokens"]),
            cacheWrite5m: intValue(usage["cache_creation_input_tokens"]),
            cacheWrite1h: cacheWrite1h,
            cacheRead: intValue(usage["cache_read_input_tokens"]),
            output: intValue(usage["output_tokens"]),
            calls: 1 // this TokenCounts represents exactly one parsed line/call
        )
    }

    // MARK: - Line parsing (shared by the full scan and the incremental scan
    // so the two can never drift apart on what counts as a billable event)

    static func parseLine(_ rawLine: some StringProtocol, project: String) -> UsageEvent? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, line.first == "{" else { return nil }

        // Substring pre-filter before the full JSON decode — only ~1 line in
        // N carries a usage block, and a byte scan is orders of magnitude
        // cheaper than decoding every line.
        guard line.contains("\"usage\"") else { return nil }

        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }

        guard let usage = findUsage(obj) else { return nil }

        guard let tsRaw = findFirst(obj, keys: ["timestamp", "created_at"]),
              let ts = parseTimestamp(tsRaw) else { return nil }

        let msgID = findFirst(obj, keys: ["id"]) ?? ""
        let reqID = findFirst(obj, keys: ["requestId", "request_id"]) ?? ""
        let dedupKey = "\(msgID)|\(reqID)"

        let modelRaw = findFirst(obj, keys: ["model"]) ?? ""
        let modelClass = WaterModel.classifyModel(modelRaw)

        let counts = tokenCounts(fromUsage: usage)
        guard counts.total() != 0 else { return nil }

        return UsageEvent(ts: ts, modelClass: modelClass, modelRaw: modelRaw, counts: counts, project: project, dedupKey: dedupKey)
    }

    // MARK: - Full scan

    /// Scans every `*.jsonl` file under `roots` from the start. Dedups
    /// globally across the whole call. Unreadable files are skipped, not
    /// fatal.
    static func iterEvents(roots: [URL]) -> [UsageEvent] {
        var events: [UsageEvent] = []
        var seen = Set<String>()
        for file in jsonlFiles(under: roots) {
            guard let data = try? Data(contentsOf: file) else { continue }
            let project = file.deletingLastPathComponent().lastPathComponent
            let content = String(decoding: data, as: UTF8.self) // errors="replace" equivalent
            for rawLine in content.split(separator: "\n", omittingEmptySubsequences: false) {
                guard let event = parseLine(rawLine, project: project) else { continue }
                if event.dedupKey != "|" {
                    if seen.contains(event.dedupKey) { continue }
                    seen.insert(event.dedupKey)
                }
                events.append(event)
            }
        }
        return events
    }

    // MARK: - Incremental tailing

    /// Reads only the bytes past `startOffset`, parses only through the
    /// last complete newline (a partial trailing line — one still being
    /// written — is never counted; it's picked up whole on the next call),
    /// and dedups only within this one batch. Returns the events found and
    /// the new offset to persist.
    static func scanNewEvents(path: URL, startOffset: Int) -> (events: [UsageEvent], newOffset: Int) {
        guard let handle = try? FileHandle(forReadingFrom: path) else { return ([], startOffset) }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: UInt64(startOffset))
        } catch {
            return ([], startOffset)
        }

        let chunk: Data
        do {
            guard let read = try handle.readToEnd(), !read.isEmpty else { return ([], startOffset) }
            chunk = read
        } catch {
            return ([], startOffset)
        }

        guard let lastNewline = chunk.lastIndex(of: 0x0A) else {
            return ([], startOffset) // no complete line yet — offset does not advance
        }

        let throughNewline = chunk.distance(from: chunk.startIndex, to: lastNewline) + 1
        let safeBytes = chunk.prefix(throughNewline)
        let newOffset = startOffset + throughNewline

        let text = String(decoding: safeBytes, as: UTF8.self)
        let project = path.deletingLastPathComponent().lastPathComponent

        var events: [UsageEvent] = []
        var seen = Set<String>()
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let event = parseLine(rawLine, project: project) else { continue }
            if event.dedupKey != "|" {
                if seen.contains(event.dedupKey) { continue }
                seen.insert(event.dedupKey)
            }
            events.append(event)
        }
        return (events, newOffset)
    }
}
