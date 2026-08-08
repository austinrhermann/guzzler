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
///
/// All file I/O (the ledger update, and the full scan a windowed range
/// needs) runs on a detached background task — never on the main actor.
/// A real user's `~/.claude/projects` can be hundreds of MB; doing that
/// work synchronously on the main thread is what was causing the UI to
/// freeze/beachball on every click and settings change.
@MainActor
final class UsageEngine: ObservableObject {
    @Published private(set) var ledger: LifetimeLedger = .empty()
    @Published private(set) var totalWaterML: Double = 0
    @Published private(set) var reading: UnitReading = waterUnits(0)
    @Published private(set) var lifetimeReading: UnitReading = waterUnits(0)
    @Published private(set) var breakdownByModel: [String: WaterModel.Breakdown] = [:]
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var isRefreshing = false

    private let settings: AppSettings
    private var watcher: FSEventsWatcher?
    private var fallbackTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    private var refreshTask: Task<Void, Never>?
    /// Set while a refresh is in flight — if settings change again before
    /// it finishes, we run one more pass afterward instead of piling up
    /// concurrent scans over the same log tree.
    private var refreshPending = false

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

    /// Kicks off a refresh in the background; returns immediately. Safe to
    /// call from a click handler — never blocks the caller.
    func refresh() {
        guard refreshTask == nil else {
            refreshPending = true
            return
        }
        isRefreshing = true
        refreshTask = Task { [weak self] in
            await self?.performRefresh()
            guard let self else { return }
            self.refreshTask = nil
            self.isRefreshing = false
            if self.refreshPending {
                self.refreshPending = false
                self.refresh()
            }
        }
    }

    private func performRefresh() async {
        let roots = TranscriptScanner.logRoots(extraRoots: settings.customLogRoots)
        let range = settings.usageRange
        let ledgerPath = LedgerStore.resolvedPath()

        let result = await Task.detached(priority: .utility) {
            Self.computeSnapshot(roots: roots, range: range, ledgerPath: ledgerPath)
        }.value

        switch result {
        case let .success((newLedger, tokensByModel)):
            ledger = newLedger
            currentTokensByModel = tokensByModel
            recompute()
            lastUpdated = Date()
            lastError = nil
        case let .failure(error):
            lastError = "\(error)"
        }
    }

    /// Everything here is safe to run off the main actor: pure file I/O and
    /// value types, no AppKit/UI touched.
    nonisolated private static func computeSnapshot(
        roots: [URL],
        range: UsageRange,
        ledgerPath: URL
    ) -> Result<(LifetimeLedger, [String: TokenCounts]), Error> {
        do {
            let ledger = try LifetimeLedgerUpdater.updateLedger(forRoots: roots, ledgerPath: ledgerPath)
            let tokensByModel: [String: TokenCounts]
            if let lookback = range.lookback {
                tokensByModel = windowedTokens(roots: roots, since: Date().addingTimeInterval(-lookback))
            } else {
                tokensByModel = ledger.tokensByModel
            }
            return .success((ledger, tokensByModel))
        } catch {
            return .failure(error)
        }
    }

    nonisolated private static func windowedTokens(roots: [URL], since cutoff: Date) -> [String: TokenCounts] {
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

        settings.$measurementSystem
            .dropFirst()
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

    /// Cheap, pure — safe to call on the main actor directly (no I/O).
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
        reading = waterUnits(total, system: settings.measurementSystem)

        let lifetimeTotal = ledger.tokensByModel.reduce(0.0) { acc, entry in
            acc + WaterModel.waterML(entry.value, modelClass: entry.key, preset: preset)
        }
        lifetimeReading = waterUnits(lifetimeTotal, system: settings.measurementSystem)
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
