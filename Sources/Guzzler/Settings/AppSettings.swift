import Foundation
import ServiceManagement

/// UserDefaults-backed settings. A plain ObservableObject so SwiftUI views
/// (SettingsView, PopoverView) can bind to it directly.
@MainActor
final class AppSettings: ObservableObject {
    private enum Keys {
        static let presetKey = "presetKey"
        static let usageRange = "usageRange"
        static let measurementSystem = "measurementSystem"
        static let launchAtLogin = "launchAtLogin"
        static let refreshInterval = "refreshIntervalSeconds"
        static let customLogPaths = "customLogPaths"
    }

    private let defaults: UserDefaults

    @Published var presetKey: String {
        didSet { defaults.set(presetKey, forKey: Keys.presetKey) }
    }
    /// How far back to total usage for the display — lifetime, or a
    /// rolling window. See `UsageRange`.
    @Published var usageRange: UsageRange {
        didSet { defaults.set(usageRange.rawValue, forKey: Keys.usageRange) }
    }
    /// Unit family for raw-volume display (mL/L vs fl oz/gal). Doesn't
    /// affect the glass/gallon-jug ladder itself — see `MeasurementSystem`.
    @Published var measurementSystem: MeasurementSystem {
        didSet { defaults.set(measurementSystem.rawValue, forKey: Keys.measurementSystem) }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
            applyLaunchAtLogin()
        }
    }
    /// How often the fallback timer re-scans, in seconds. FSEvents is the
    /// primary trigger; this just guards against a missed/coalesced event.
    @Published var refreshIntervalSeconds: Double {
        didSet { defaults.set(refreshIntervalSeconds, forKey: Keys.refreshInterval) }
    }
    @Published var customLogPaths: [String] {
        didSet { defaults.set(customLogPaths, forKey: Keys.customLogPaths) }
    }

    var customLogRoots: [URL] { customLogPaths.map { URL(fileURLWithPath: $0) } }
    var preset: Preset { Presets.all[presetKey] ?? Presets.default }

    /// Old preset keys retired when the water model moved from four presets
    /// to six — remapped to their closest new equivalent so a user who'd
    /// explicitly picked one doesn't get silently bounced to `balanced`
    /// (the fallback `Presets.all[presetKey] ?? Presets.default` would
    /// otherwise apply with no explanation).
    private static let retiredPresetKeys: [String: String] = [
        "industry_average": "legacy_pessimistic",
        "google_reported": "google_calibration",
    ]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedPresetKey = defaults.string(forKey: Keys.presetKey) ?? Presets.defaultKey
        let migratedPresetKey = Self.retiredPresetKeys[storedPresetKey] ?? storedPresetKey
        presetKey = migratedPresetKey
        if migratedPresetKey != storedPresetKey {
            // `didSet` doesn't fire for a property's initial assignment in
            // its own initializer — persist the migrated key explicitly so
            // this only has to run once, not silently re-migrate every launch.
            defaults.set(migratedPresetKey, forKey: Keys.presetKey)
        }
        usageRange = UsageRange(rawValue: defaults.string(forKey: Keys.usageRange) ?? "") ?? .lifetime
        measurementSystem = MeasurementSystem(rawValue: defaults.string(forKey: Keys.measurementSystem) ?? "") ?? .metric
        launchAtLogin = defaults.bool(forKey: Keys.launchAtLogin)
        refreshIntervalSeconds = (defaults.object(forKey: Keys.refreshInterval) as? Double) ?? 30
        customLogPaths = defaults.stringArray(forKey: Keys.customLogPaths) ?? []
        applyLaunchAtLogin() // reconcile the stored preference with reality
    }

    private func applyLaunchAtLogin() {
        do {
            if launchAtLogin {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Best-effort. SMAppService requires a proper bundle identity to
            // register a login item; under `swift run` (no signed bundle)
            // this reliably fails — that's expected in dev, not a bug.
        }
    }
}
