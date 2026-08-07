import Foundation

/// One day's usage, for the popover's sparkline.
struct DailyRollup: Equatable, Identifiable {
    var id: String { day }
    let day: String // "yyyy-MM-dd", local calendar
    let tokensByModel: [String: TokenCounts]
    let events: Int

    var totalTokens: Int { tokensByModel.values.reduce(0) { $0 + $1.total() } }

    func waterML(preset: Preset) -> Double {
        tokensByModel.reduce(0.0) { acc, entry in
            acc + WaterModel.waterML(entry.value, modelClass: entry.key, preset: preset)
        }
    }
}

/// Computes per-day rollups from a full transcript scan, for the popover's
/// sparkline. Deliberately not persisted: a full scan is ~170ms/MB, and this
/// only runs when the popover opens, not on every menu bar refresh. If a
/// user's history grows large enough to make that noticeable, a persisted
/// cache (keyed the same way as the lifetime ledger) is the natural next
/// step — see CLAUDE.md's third scanner mitigation.
enum UsageStore {
    static func dailyRollups(
        roots: [URL],
        days: Int = 14,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [DailyRollup] {
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.calendar = calendar
        dayFormatter.timeZone = calendar.timeZone

        let startOfToday = calendar.startOfDay(for: now)
        guard let windowStart = calendar.date(byAdding: .day, value: -(days - 1), to: startOfToday) else {
            return []
        }

        var tokensByDay: [String: [String: TokenCounts]] = [:]
        var eventsByDay: [String: Int] = [:]

        for event in TranscriptScanner.iterEvents(roots: roots) where event.ts >= windowStart {
            let key = dayFormatter.string(from: event.ts)
            tokensByDay[key, default: [:]][event.modelClass, default: TokenCounts()] += event.counts
            eventsByDay[key, default: 0] += 1
        }

        var result: [DailyRollup] = []
        for offset in stride(from: days - 1, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: startOfToday) else { continue }
            let key = dayFormatter.string(from: day)
            result.append(DailyRollup(day: key, tokensByModel: tokensByDay[key] ?? [:], events: eventsByDay[key] ?? 0))
        }
        return result
    }
}
