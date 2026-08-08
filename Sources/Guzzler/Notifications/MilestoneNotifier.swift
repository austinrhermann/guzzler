import Combine
import Foundation
import UserNotifications

/// Fires a local notification when a glass or jug is finished — text from
/// the same ladder logic that drives the icon, not reinvented here. Dedups
/// via a persisted "last notified whole count" per tier so a milestone
/// never fires twice, and a tier change (glass -> jug) resets the baseline
/// so a fresh jug's "1" isn't mistaken for the glass tier's "1".
@MainActor
final class MilestoneNotifier {
    private enum Keys {
        static let lastNotifiedTier = "milestoneLastNotifiedTier"
        static let lastNotifiedWhole = "milestoneLastNotifiedWhole"
    }

    private let defaults: UserDefaults
    private var authorized = false
    private var cancellable: AnyCancellable?

    init(engine: UsageEngine, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        requestAuthorizationIfBundled()
        // Always the lifetime reading, never the display range — a
        // "finished a glass" achievement shouldn't un-fire because the
        // user has the menu bar showing a rolling window.
        cancellable = engine.$lifetimeReading.sink { [weak self] reading in self?.consider(reading: reading) }
    }

    /// UserNotifications requires a proper signed app bundle — calling it
    /// from a bare `swift run` / unbundled dev binary (no Info.plist,
    /// `Bundle.main.bundleIdentifier == nil`) can throw at the ObjC layer.
    /// Skip entirely outside a real bundle rather than crash the dev loop.
    private func requestAuthorizationIfBundled() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            if let error {
                // The most common cause here is an ad-hoc-signed bundle —
                // UNUserNotificationCenter needs real bundle identity to
                // grant authorization, so this errors out on an unsigned
                // build and milestone notifications silently never fire.
                // Logged rather than surfaced in-app since there's no
                // notification center to post *to* until this succeeds.
                NSLog("Guzzler: notification authorization failed (\(error.localizedDescription)) — milestone notifications won't appear. This is expected on an unsigned/ad-hoc-signed build.")
            }
            Task { @MainActor in self?.authorized = granted }
        }
    }

    /// Pure decision logic, factored out so it's testable without mocking
    /// UserNotifications or UserDefaults. A tier change resets the
    /// baseline — a fresh jug's "1" is a different milestone than the
    /// glass tier's "1".
    nonisolated static func shouldNotify(reading: UnitReading, lastNotifiedTier: Int, lastNotifiedWhole: Int) -> Bool {
        guard reading.unit != nil, reading.whole >= 1 else { return false }
        let baseline = (lastNotifiedTier == reading.tier) ? lastNotifiedWhole : 0
        return reading.whole > baseline
    }

    private func consider(reading: UnitReading) {
        guard authorized, let unit = reading.unit else { return }
        let lastTier = defaults.integer(forKey: Keys.lastNotifiedTier)
        let lastWhole = defaults.integer(forKey: Keys.lastNotifiedWhole)
        guard Self.shouldNotify(reading: reading, lastNotifiedTier: lastTier, lastNotifiedWhole: lastWhole) else { return }

        notify(unit: unit, whole: reading.whole)
        defaults.set(reading.tier, forKey: Keys.lastNotifiedTier)
        defaults.set(reading.whole, forKey: Keys.lastNotifiedWhole)
    }

    private func notify(unit: WaterUnit, whole: Int) {
        let content = UNMutableNotificationContent()
        let noun = whole == 1 ? unit.singular : unit.plural
        content.title = "Guzzler"
        content.body = "You've finished \(whole) \(noun) of water."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "guzzler.milestone.\(unit.key).\(whole)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
