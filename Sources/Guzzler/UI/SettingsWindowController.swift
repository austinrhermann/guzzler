import AppKit
import SwiftUI

/// Hosts SettingsView in a plain NSWindow. Even in an LSUIElement app, a
/// window opened on demand works fine — it just doesn't get a Dock icon.
@MainActor
final class SettingsWindowController: NSWindowController {
    convenience init(settings: AppSettings) {
        let hosting = NSHostingController(rootView: SettingsView(settings: settings))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Guzzler Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        self.init(window: window)
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }
}
