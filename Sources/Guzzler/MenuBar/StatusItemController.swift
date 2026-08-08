import AppKit
import Combine
import CoreGraphics
import SwiftUI

/// Owns the status item, the custom-drawn icon, and the popover it opens.
/// The icon is a `WaterlineIconView` installed into `statusItem.button` —
/// not a regenerated `NSImage` per frame — sized dynamically via
/// `statusItemWidth(multiplierText:)` whenever the "xN" text changes.
@MainActor
final class StatusItemController: NSObject {
    private let statusItem: NSStatusItem
    private let iconView: WaterlineIconView
    private let popover: NSPopover
    private let engine: UsageEngine
    private let settings: AppSettings
    private var settingsWindowController: SettingsWindowController?
    private var cancellables: Set<AnyCancellable> = []

    /// Explicit autosave name so the "preferred position" defaults key is
    /// stable (`NSStatusItem Preferred Position GuzzlerStatusItem`) instead
    /// of AppKit's auto-assigned `Item-0`, which isn't guaranteed to stay
    /// pointed at this item across relaunches. Also lets us seed a default
    /// below.
    private static let autosaveName = "GuzzlerStatusItem"

    init(engine: UsageEngine, settings: AppSettings) {
        self.engine = engine
        self.settings = settings

        Self.seedDefaultPositionIfNeeded()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = Self.autosaveName
        iconView = WaterlineIconView(frame: NSRect(x: 0, y: 0, width: WaveTuning.boxPoints, height: WaveTuning.boxPoints))
        popover = NSPopover()

        super.init()

        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: PopoverView(
                engine: engine,
                settings: settings,
                onOpenSettings: { [weak self] in self?.openSettings() },
                onQuit: { NSApp.terminate(nil) }
            )
        )

        if let button = statusItem.button {
            button.image = nil
            button.title = ""
            iconView.frame = button.bounds
            iconView.autoresizingMask = [.width, .height]
            button.addSubview(iconView)
            button.target = self
            button.action = #selector(togglePopover)
        }

        updateIcon(animate: false)
        observeEngine()
        observeWorkspace()
        logIfMenuBarHasNoRoom()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    /// Seeds a default preferred position the first time Guzzler ever runs.
    /// With no preference on file, macOS assigns whatever default slot is
    /// free at launch — under a menu bar manager (Ice, Bartender) that can
    /// land in the "hidden" section on every relaunch, since there's
    /// nothing pinning it in place. A stored position makes it sticky like
    /// any other status item. Only ever sets it once; after that the user
    /// (or the OS) owns the position by dragging it.
    private static func seedDefaultPositionIfNeeded() {
        let key = "NSStatusItem Preferred Position \(autosaveName)"
        guard UserDefaults.standard.object(forKey: key) == nil else { return }
        UserDefaults.standard.set(350, forKey: key)
    }

    /// On a sufficiently full menu bar, macOS creates the status item but
    /// never actually composites it on screen — no icon, no window, no
    /// error, indistinguishable from a crash from the user's side. Checked
    /// shortly after creation (menu bar layout isn't necessarily settled on
    /// the same run loop turn) by comparing the item's window against the
    /// on-screen window list.
    private func logIfMenuBarHasNoRoom() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, let window = self.statusItem.button?.window else { return }
            let windowNumber = window.windowNumber
            guard windowNumber > 0 else { return }
            let onScreen = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: AnyObject]] ?? []
            let isOnScreen = onScreen.contains { ($0[kCGWindowNumber as String] as? Int) == windowNumber }
            if !isOnScreen {
                NSLog("Guzzler: the menu bar status item was created but macOS didn't give it room to display — the menu bar is likely full. Free up space, or use a menu bar manager (Ice, Bartender) to make room.")
            }
        }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            engine.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            iconView.popoverWillOpen()
        }
    }

    private func openSettings() {
        popover.performClose(nil)
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(settings: settings)
        }
        settingsWindowController?.show()
    }

    private func observeEngine() {
        engine.$reading
            .sink { [weak self] reading in self?.updateIcon(reading: reading, animate: true) }
            .store(in: &cancellables)
    }

    private func updateIcon(reading: UnitReading? = nil, animate: Bool) {
        let current = reading ?? engine.reading
        let multiplierText = current.menuBarText()
        statusItem.length = statusItemWidth(multiplierText: multiplierText)
        iconView.update(fraction: CGFloat(current.fraction), tier: current.tier, multiplierText: multiplierText, animate: animate)
    }

    /// Suspends animation on sleep — no point animating what nobody can
    /// see. (Full menu-bar-occlusion detection is a reasonable follow-up;
    /// sleep is the one that actually matters for battery.)
    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(handleWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(handleDidWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func handleWillSleep() {
        iconView.suspendAnimation()
    }

    @objc private func handleDidWake() {
        iconView.resumeAnimationIfNeeded()
        engine.refresh()
    }
}

extension StatusItemController: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        iconView.popoverDidClose()
    }
}
