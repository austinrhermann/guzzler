import AppKit
import Combine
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

    init(engine: UsageEngine, settings: AppSettings) {
        self.engine = engine
        self.settings = settings

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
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
        observeSettings()
        observeWorkspace()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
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

    private func observeSettings() {
        Publishers.CombineLatest(settings.$vesselShape, settings.$monochrome)
            .sink { [weak self] _, _ in self?.updateIcon(animate: false) }
            .store(in: &cancellables)
    }

    private func updateIcon(reading: UnitReading? = nil, animate: Bool) {
        let current = reading ?? engine.reading
        let multiplierText = current.menuBarText()
        statusItem.length = statusItemWidth(multiplierText: multiplierText)
        iconView.shapePreference = settings.vesselShape
        iconView.monochrome = settings.monochrome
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
