import AppKit

/// M0 placeholder — a static system glyph, no custom drawing yet. The
/// hand-drawn wave/vessel icon (`WaveTuning`, clip-and-fill rendering) is
/// M3, not this pass.
@MainActor
final class StatusItemController {
    private let statusItem: NSStatusItem

    init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "drop", accessibilityDescription: "Guzzler")

        let menu = NSMenu()
        menu.addItem(withTitle: "Quit Guzzler", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }
}
