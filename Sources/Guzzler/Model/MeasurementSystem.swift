import Foundation

/// Which unit family raw volumes are displayed in — the sub-glass reading
/// and the raw-volume subheadline beneath the ladder text. The glass /
/// gallon-jug ladder itself never changes (see `WaterLadder` — that's
/// fixed, don't relitigate it); this only affects what `formatVolume`
/// prints.
enum MeasurementSystem: String, CaseIterable, Codable {
    case metric
    case imperial

    var label: String {
        switch self {
        case .metric: return "Metric (mL, L)"
        case .imperial: return "Imperial (oz, gal)"
        }
    }
}
