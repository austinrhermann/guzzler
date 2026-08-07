import CoreServices
import Foundation

/// Recursively watches a set of directories for changes via FSEvents,
/// coalescing bursts into one callback. Cheap: one FSEvents subscription,
/// no polling.
final class FSEventsWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void
    private let queue = DispatchQueue(label: "io.guzzler.fsevents")
    private let paths: [String]
    private let latency: CFTimeInterval

    init?(paths: [String], latency: CFTimeInterval = 2.0, onChange: @escaping () -> Void) {
        guard !paths.isEmpty else { return nil }
        self.paths = paths
        self.latency = latency
        self.onChange = onChange
    }

    /// Must be called after construction — needs a fully-initialized `self`
    /// to hand FSEvents a stable context pointer.
    func start() {
        guard stream == nil else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientInfo, _, _, _, _ in
            guard let clientInfo else { return }
            Unmanaged<FSEventsWatcher>.fromOpaque(clientInfo).takeUnretainedValue().onChange()
        }

        guard let streamRef = FSEventStreamCreate(
            nil,
            callback,
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            UInt32(kFSEventStreamCreateFlagNoDefer)
        ) else { return }

        FSEventStreamSetDispatchQueue(streamRef, queue)
        FSEventStreamStart(streamRef)
        stream = streamRef
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
