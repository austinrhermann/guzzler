// Guzzler — entry point.
//
// Kept deliberately trivial for now: no AppKit yet. Real app lifecycle
// (NSApplication, the status item) lands once Usage/ and Model/ are ported
// and verified in isolation — see the plan's execution order.
//
// All app-lifecycle side effects must live inside main() (never at
// file/type scope) so `@testable import Guzzler` never triggers them.

@main
struct GuzzlerApp {
    static func main() {
        print("Guzzler (scaffold)")
    }
}
