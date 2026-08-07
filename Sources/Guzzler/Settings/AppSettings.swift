import Foundation
import ServiceManagement

/// UserDefaults-backed settings. A plain ObservableObject so SwiftUI views
/// (SettingsView, PopoverView) can bind to it directly.
@MainActor
final class AppSettings: ObservableObject {
    private enum Keys {
        static let presetKey = "presetKey"
        static let vesselShape = "vesselShape"
        static let monochrome = "monochrome"
        static let launchAtLogin = "launchAtLogin"
        static let refreshInterval = "refreshIntervalSeconds"
        static let customLogPaths = "customLogPaths"
    }

    private let defaults: UserDefaults

    @Published var presetKey: String {
        didSet { defaults.set(presetKey, forKey: Keys.presetKey) }
    }
    @Published var vesselShape: VesselShape {
        didSet { defaults.set(vesselShape.rawValue, forKey: Keys.vesselShape) }
    }
    @Published var monochrome: Bool {
        didSet { defaults.set(monochrome, forKey: Keys.monochrome) }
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        presetKey = defaults.string(forKey: Keys.presetKey) ?? Presets.defaultKey
        vesselShape = VesselShape(rawValue: defaults.string(forKey: Keys.vesselShape) ?? "") ?? .auto
        monochrome = defaults.bool(forKey: Keys.monochrome)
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
