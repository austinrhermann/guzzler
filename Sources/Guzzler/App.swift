import AppKit
import Foundation

// Guzzler — entry point.
//
// All app-lifecycle side effects live inside main() (never at file/type
// scope) so `@testable import Guzzler` never triggers them.

@main
struct GuzzlerApp {
    static func main() {
        if CLI.run(arguments: Array(CommandLine.arguments.dropFirst())) {
            return
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory) // no Dock icon, even without a bundle's LSUIElement

        let settings = AppSettings()
        let engine = UsageEngine(settings: settings)
        let notifier = MilestoneNotifier(engine: engine)
        let controller = StatusItemController(engine: engine, settings: settings)
        withExtendedLifetime((controller, notifier, engine, settings)) {
            app.run()
        }
    }
}
