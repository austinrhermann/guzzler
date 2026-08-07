import Foundation

/// A small ledger that only ever grows. Every run, it reads each transcript
/// file starting from the byte offset it stopped at last time — never
/// re-reading old bytes — and folds any new usage into a running total.
/// Delete the source file tomorrow and the total doesn't move; it already
/// counted what was there. Ported from
/// reference/waterline/prototype/ledger_store.py + the ledger-tailing
/// functions in waterline.py.
struct LifetimeLedger: Codable {
    static let currentSchema = "guzzler-ledger/v1"

    struct FileEntry: Codable, Equatable {
        var offset: Int
        var size: Int
    }

    var schema: String
    var createdAt: Date
    var updatedAt: Date
    var requests: Int
    /// Real `Date`s, compared directly — Python's dict-only ledger had to
    /// compare these as fixed-width UTC ISO8601 strings; Swift doesn't need
    /// that workaround. Still serialized as ISO8601 on disk for legibility.
    var firstEvent: Date?
    var lastEvent: Date?
    var tokensByModel: [String: TokenCounts]
    var files: [String: FileEntry]

    static func empty() -> LifetimeLedger {
        let now = Date()
        return LifetimeLedger(
            schema: currentSchema,
            createdAt: now,
            updatedAt: now,
            requests: 0,
            firstEvent: nil,
            lastEvent: nil,
            tokensByModel: [:],
            files: [:]
        )
    }

    var tokensTotal: Int {
        tokensByModel.values.reduce(0) { $0 + $1.total() }
    }

    /// Folds one usage event into the running totals. Pure addition —
    /// there is no code path that decrements `tokensByModel` or `requests`,
    /// which is what makes deletion/truncation unable to reduce the total.
    mutating func note(event: UsageEvent) {
        tokensByModel[event.modelClass, default: TokenCounts()] += event.counts
        requests += 1
        if firstEvent == nil || event.ts < firstEvent! { firstEvent = event.ts }
        if lastEvent == nil || event.ts > lastEvent! { lastEvent = event.ts }
    }

    func fileEntry(for key: String) -> FileEntry {
        files[key] ?? FileEntry(offset: 0, size: 0)
    }
}

extension TokenCounts {
    static func += (lhs: inout TokenCounts, rhs: TokenCounts) {
        lhs = lhs + rhs
    }
}

enum LedgerStore {
    static let ledgerPathEnvVar = "GUZZLER_LEDGER" // reserved; not wired to a CLI yet (M6)

    static let defaultLedgerPath =
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".guzzler/ledger.json")

    static func resolvedPath(override: URL? = nil) -> URL {
        if let override { return override }
        if let envPath = ProcessInfo.processInfo.environment[ledgerPathEnvVar] {
            return URL(fileURLWithPath: envPath)
        }
        return defaultLedgerPath
    }

    /// Loads the ledger at `path`, or a fresh empty one if it's missing,
    /// unreadable, or tagged with a schema this build doesn't understand.
    /// Never throws — a corrupt ledger is not worth crashing over.
    static func load(from path: URL) -> LifetimeLedger {
        guard let data = try? Data(contentsOf: path) else { return .empty() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let ledger = try? decoder.decode(LifetimeLedger.self, from: data),
              ledger.schema == LifetimeLedger.currentSchema else {
            return .empty()
        }
        return ledger
    }

    /// Atomic write: encode to a temp file in the *same directory* as the
    /// target (required for an atomic rename on the same filesystem), fsync,
    /// then atomically swap it onto the final path. On any failure, the temp
    /// file is removed and the error rethrown.
    static func save(_ ledger: LifetimeLedger, to path: URL) throws {
        let dir = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(ledger)

        let tempURL = dir.appendingPathComponent(".ledger-\(UUID().uuidString).tmp")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)

        do {
            let handle = try FileHandle(forWritingTo: tempURL)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            _ = try FileManager.default.replaceItemAt(path, withItemAt: tempURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }
}

enum LifetimeLedgerUpdater {
    /// Brings the ledger up to date against every `*.jsonl` file under
    /// `roots`, then persists it. Per file:
    ///  - unchanged (`size <= offset`): a cheap `stat()`, nothing else — the
    ///    file entry is left untouched, matching the reference's `continue`.
    ///  - truncated/rotated (`size < offset`): the local offset entry is
    ///    reset to `{0, 0}` so the file rescans from the top, but
    ///    `tokensByModel` is never touched — old counted bytes stay counted.
    ///  - grown: only the new bytes (via `TranscriptScanner.scanNewEvents`)
    ///    are folded in, then the new `{offset, size}` is persisted.
    @discardableResult
    static func updateLedger(forRoots roots: [URL], ledgerPath: URL = LedgerStore.defaultLedgerPath) throws -> LifetimeLedger {
        var ledger = LedgerStore.load(from: ledgerPath)

        for file in TranscriptScanner.jsonlFiles(under: roots) {
            let key = file.resolvingSymlinksInPath().path
            var entry = ledger.fileEntry(for: key)

            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { continue }

            if size < entry.offset {
                // Whatever was already counted from the old content stays
                // counted (that's the whole point of a ledger); just resume
                // from the top of what's there now.
                entry = LifetimeLedger.FileEntry(offset: 0, size: 0)
            }

            if size <= entry.offset {
                continue // nothing new to read
            }

            let (events, newOffset) = TranscriptScanner.scanNewEvents(path: file, startOffset: entry.offset)
            for event in events {
                ledger.note(event: event)
            }
            ledger.files[key] = LifetimeLedger.FileEntry(offset: newOffset, size: size)
        }

        ledger.updatedAt = Date()
        try LedgerStore.save(ledger, to: ledgerPath)
        return ledger
    }
}
