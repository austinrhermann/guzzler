import Combine
import Foundation

/// Single source of truth for live usage stats, consumed by both the menu
/// bar icon and the popover. Refreshes on FSEvents changes to the log
/// roots (debounced ~2s) and on a fallback timer, in case an event is
/// missed or coalesced away.
///
/// `reading`/`totalWaterML` respect `AppSettings.usageRange` (lifetime or a
/// rolling window). `lifetimeReading` always reflects the persisted ledger
/// regardless of that setting — `MilestoneNotifier` uses this one, since a
/// "finished a glass" achievement shouldn't un-fire just because a rolling
/// window slid past it.
@MainActor
final class UsageEngine: ObservableObject {
    @Published private(set) var ledger: LifetimeLedger = .empty()
    @Published private(set) var totalWaterML: Double = 0
    @Published private(set) var reading: UnitReading = waterUnits(0)
    @Published private(set) var lifetimeReading: UnitReading = waterUnits(0)
    @Published private(set) var breakdownByModel: [String: WaterModel.Breakdown] = [:]
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var lastError: String?

    private let settings: AppSettings
    private var watcher: FSEventsWatcher?
    private var fallbackTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []

    /// The token counts backing the currently-displayed range (lifetime or
    /// windowed) — not necessarily the same as the ledger's lifetime totals.
    private var currentTokensByModel: [String: TokenCounts] = [:]

    /// Token counts summed across all model classes, for the current range.
    var totalTokenCounts: TokenCounts {
        currentTokensByModel.values.reduce(TokenCounts()) { $0 + $1 }
    }

    /// IT energy summed across all model classes, for the current range.
    var energyWhTotal: Double {
        breakdownByModel.values.reduce(0) { $0 + $1.energyWhIT }
    }

    init(settings: AppSettings) {
        self.settings = settings
        refresh()
        startWatching()
        startFallbackTimer()
        observeSettings()
    }

    /// Updates the lifetime ledger, then recomputes whatever range is
    /// currently selected. The ledger update is cheap when nothing changed
    /// (one `stat()` per unchanged file); a non-lifetime range additionally
    /// does a full transcript scan filtered to the lookback window — see
    /// `UsageStore`'s sparkline for the same trade-off and why it's fine at
    /// today's scale.
    func refresh() {
        let roots = TranscriptScanner.logRoots(extraRoots: settings.customLogRoots)
        do {
            ledger = try LifetimeLedgerUpdater.updateLedger(forRoots: roots, ledgerPath: LedgerStore.resolvedPath())
            if let lookback = settings.usageRange.lookback {
                currentTokensByModel = Self.windowedTokens(roots: roots, since: Date().addingTimeInterval(-lookback))
            } else {
                currentTokensByModel = ledger.tokensByModel
            }
            recompute()
            lastUpdated = Date()
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
    }

    private static func windowedTokens(roots: [URL], since cutoff: Date) -> [String: TokenCounts] {
        var byModel: [String: TokenCounts] = [:]
        for event in TranscriptScanner.iterEvents(roots: roots) where event.ts >= cutoff {
            byModel[event.modelClass, default: TokenCounts()] += event.counts
        }
        return byModel
    }

    /// Reactively wires settings changes to the right response: a preset
    /// change only needs a cheap recompute (no I/O); a change to the usage
    /// window, watched paths, or refresh interval needs a real refresh.
    private func observeSettings() {
        settings.$presetKey
            .dropFirst() // skip the value already reflected by init's refresh()
            .sink { [weak self] _ in self?.recompute() }
            .store(in: &cancellables)

        settings.$usageRange
            .dropFirst()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        Publishers.CombineLatest(settings.$customLogPaths, settings.$refreshIntervalSeconds)
            .dropFirst()
            .sink { [weak self] _, _ in self?.watchedRootsOrIntervalChanged() }
            .store(in: &cancellables)
    }

    private func watchedRootsOrIntervalChanged() {
        watcher?.stop()
        startWatching()
        startFallbackTimer()
        refresh()
    }

    private func recompute() {
        let preset = settings.preset

        var total = 0.0
        var perModel: [String: WaterModel.Breakdown] = [:]
        for (modelClass, counts) in currentTokensByModel {
            let breakdown = WaterModel.waterBreakdown(counts, modelClass: modelClass, preset: preset)
            perModel[modelClass] = breakdown
            total += breakdown.waterMLTotal
        }
        breakdownByModel = perModel
        totalWaterML = total
        reading = waterUnits(total)

        let lifetimeTotal = ledger.tokensByModel.reduce(0.0) { acc, entry in
            acc + WaterModel.waterML(entry.value, modelClass: entry.key, preset: preset)
        }
        lifetimeReading = waterUnits(lifetimeTotal)
    }

    private func startWatching() {
        let paths = TranscriptScanner.logRoots(extraRoots: settings.customLogRoots).map(\.path)
        let newWatcher = FSEventsWatcher(paths: paths, latency: 2.0) { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        newWatcher?.start()
        watcher = newWatcher
    }

    private func startFallbackTimer() {
        fallbackTimer?.invalidate()
        let interval = max(5, settings.refreshIntervalSeconds)
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
}
