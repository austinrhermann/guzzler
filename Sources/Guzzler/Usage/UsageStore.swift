import Foundation

/// A persisted daily rollup, for the `today`/`week`/`month` popover views.
/// Shape only — no consumer yet. See CLAUDE.md's third scanner mitigation
/// (persisted daily rollup cache) and milestone M4.
struct DailyRollup: Codable, Equatable {
    let day: String // "YYYY-MM-DD"
    let counts: [String: TokenCounts] // keyed by modelClass
    let events: Int
}

// TODO(M4): daily rollup cache in ~/Library/Application Support/Guzzler/,
// feeding the popover's today/week/month views. Startup should paint from
// cache in <100ms, then reconcile in the background; days before today are
// immutable once passed and should never be re-scanned. Not built yet —
// there's no popover UI to consume it.
final class UsageStore {}
