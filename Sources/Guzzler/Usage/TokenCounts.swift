import Foundation

/// Token counts by billing class. Field names mirror the JSON on disk
/// (ledger + Claude Code transcripts) exactly — see
/// reference/waterline/prototype/water_model.py's TokenCounts.
struct TokenCounts: Codable, Equatable {
    var input: Int = 0
    var cacheWrite5m: Int = 0
    var cacheWrite1h: Int = 0
    var cacheRead: Int = 0
    var output: Int = 0
    /// How many API calls this bucket aggregates. Needed by `WaterModel` to
    /// average context length for the attention cross-term
    /// (`avgContext = promptTokens/calls + output/calls/2`). Defaults to
    /// **0**, not 1 — this struct is folded via `reduce(TokenCounts()) { $0 + $1 }`
    /// throughout the codebase, and a default of 1 would silently inflate
    /// every aggregate's call count by one every time a fresh zero-valued
    /// accumulator is folded in. Code that builds one of these from a single
    /// parsed usage event (`TranscriptScanner.tokenCounts(fromUsage:)`) sets
    /// this to 1 explicitly.
    var calls: Int = 0

    enum CodingKeys: String, CodingKey {
        case input
        case cacheWrite5m = "cache_write_5m"
        case cacheWrite1h = "cache_write_1h"
        case cacheRead = "cache_read"
        case output
        case calls = "n_calls"
    }

    /// Custom decode so ledgers persisted before `calls` existed still load
    /// — a missing key defaults to 0 instead of failing the whole decode
    /// (which would otherwise look like a schema mismatch to `LedgerStore`
    /// and silently discard a user's entire lifetime ledger). `encode(to:)`
    /// stays auto-synthesized.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        input = try c.decodeIfPresent(Int.self, forKey: .input) ?? 0
        cacheWrite5m = try c.decodeIfPresent(Int.self, forKey: .cacheWrite5m) ?? 0
        cacheWrite1h = try c.decodeIfPresent(Int.self, forKey: .cacheWrite1h) ?? 0
        cacheRead = try c.decodeIfPresent(Int.self, forKey: .cacheRead) ?? 0
        output = try c.decodeIfPresent(Int.self, forKey: .output) ?? 0
        calls = try c.decodeIfPresent(Int.self, forKey: .calls) ?? 0
    }

    init(input: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0, output: Int = 0, calls: Int = 0) {
        self.input = input
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
        self.output = output
        self.calls = calls
    }

    func total() -> Int {
        input + cacheWrite5m + cacheWrite1h + cacheRead + output
    }

    static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: lhs.input + rhs.input,
            cacheWrite5m: lhs.cacheWrite5m + rhs.cacheWrite5m,
            cacheWrite1h: lhs.cacheWrite1h + rhs.cacheWrite1h,
            cacheRead: lhs.cacheRead + rhs.cacheRead,
            output: lhs.output + rhs.output,
            calls: lhs.calls + rhs.calls
        )
    }
}
