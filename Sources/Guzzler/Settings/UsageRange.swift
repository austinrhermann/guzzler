import Foundation

/// How far back to total usage for the menu bar / popover display.
/// `.lifetime` reads the persisted ledger (survives log rotation/deletion);
/// every other case is a rolling window computed from a live transcript
/// scan filtered to `now - lookback`. Milestone notifications always use
/// the lifetime total regardless of this setting — see `MilestoneNotifier`.
enum UsageRange: String, CaseIterable, Codable {
    case lifetime
    case oneYear, sixMonths, fourMonths, oneMonth
    case oneWeek, threeDays, oneDay
    case twelveHours, sixHours, threeHours, oneHour

    var label: String {
        switch self {
        case .lifetime: return "Lifetime"
        case .oneYear: return "Past year"
        case .sixMonths: return "Past 6 months"
        case .fourMonths: return "Past 4 months"
        case .oneMonth: return "Past month"
        case .oneWeek: return "Past week"
        case .threeDays: return "Past 3 days"
        case .oneDay: return "Past day"
        case .twelveHours: return "Past 12 hours"
        case .sixHours: return "Past 6 hours"
        case .threeHours: return "Past 3 hours"
        case .oneHour: return "Past hour"
        }
    }

    /// Seconds to look back from now. `nil` means no cutoff — the
    /// lifetime ledger.
    var lookback: TimeInterval? {
        let day = 86400.0
        switch self {
        case .lifetime: return nil
        case .oneYear: return 365 * day
        case .sixMonths: return 182 * day
        case .fourMonths: return 121 * day
        case .oneMonth: return 30 * day
        case .oneWeek: return 7 * day
        case .threeDays: return 3 * day
        case .oneDay: return day
        case .twelveHours: return 12 * 3600
        case .sixHours: return 6 * 3600
        case .threeHours: return 3 * 3600
        case .oneHour: return 3600
        }
    }
}
