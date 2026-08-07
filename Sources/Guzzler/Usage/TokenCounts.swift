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

    enum CodingKeys: String, CodingKey {
        case input
        case cacheWrite5m = "cache_write_5m"
        case cacheWrite1h = "cache_write_1h"
        case cacheRead = "cache_read"
        case output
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
            output: lhs.output + rhs.output
        )
    }
}
