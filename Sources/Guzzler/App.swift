import Foundation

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
        #if DEBUG
        if CommandLine.arguments.contains("--dump-usage-json") {
            dumpUsageJSON()
            return
        }
        #endif
        print("Guzzler (scaffold)")
    }
}

#if DEBUG
/// M1 acceptance aid: a full scan over the real log roots, printed as JSON
/// for a manual diff against
/// `reference/waterline/prototype/waterline.py --range all --json --no-ledger`.
/// Never touches AppKit — diagnostic only, not the start of the real M6 CLI.
private func dumpUsageJSON() {
    let roots = TranscriptScanner.logRoots()
    let events = TranscriptScanner.iterEvents(roots: roots)

    var total = TokenCounts()
    for event in events { total = total + event.counts }

    let payload: [String: Any] = [
        "tokens": [
            "input": total.input,
            "cache_write_5m": total.cacheWrite5m,
            "cache_write_1h": total.cacheWrite1h,
            "cache_read": total.cacheRead,
            "output": total.output,
        ],
        "tokens_total": total.total(),
        "requests": events.count,
    ]

    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .prettyPrinted]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
    }
}
#endif
