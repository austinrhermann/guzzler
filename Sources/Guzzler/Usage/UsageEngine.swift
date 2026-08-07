import Combine
import Foundation

/// Single source of truth for live usage stats, consumed by both the menu
/// bar icon and the popover. Refreshes on FSEvents changes to the log
/// roots (debounced ~2s) and on a fallback timer, in case an event is
/// missed or coalesced away.
@MainActor
final class UsageEngine: ObservableObject {
    @Published private(set) var ledger: LifetimeLedger = .empty()
    @Published private(set) var totalWaterML: Double = 0
    @Published private(set) var reading: UnitReading = waterUnits(0)
    @Published private(set) var breakdownByModel: [String: WaterModel.Breakdown] = [:]
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var lastError: String?

    private let settings: AppSettings
    private var watcher: FSEventsWatcher?
    private var fallbackTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []

    /// Token counts summed across all model classes.
    var totalTokenCounts: TokenCounts {
        ledger.tokensByModel.values.reduce(TokenCounts()) { $0 + $1 }
    }

    /// IT energy summed across all model classes.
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

    /// A full ledger update against the current log roots. Cheap when
    /// nothing changed (one `stat()` per unchanged file).
    func refresh() {
        let roots = TranscriptScanner.logRoots(extraRoots: settings.customLogRoots)
        do {
            ledger = try LifetimeLedgerUpdater.updateLedger(forRoots: roots, ledgerPath: LedgerStore.resolvedPath())
            recomputeWater()
            lastUpdated = Date()
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
    }

    /// Reactively wires settings changes to the right response: a preset
    /// change only needs a cheap recompute (no I/O); a change to the
    /// watched paths or refresh interval needs the watcher/timer restarted.
    private func observeSettings() {
        settings.$presetKey
            .dropFirst() // skip the value already reflected by init's refresh()
            .sink { [weak self] _ in self?.recomputeWater() }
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

    private func recomputeWater() {
        let preset = settings.preset
        var total = 0.0
        var perModel: [String: WaterModel.Breakdown] = [:]
        for (modelClass, counts) in ledger.tokensByModel {
            let breakdown = WaterModel.waterBreakdown(counts, modelClass: modelClass, preset: preset)
            perModel[modelClass] = breakdown
            total += breakdown.waterMLTotal
        }
        breakdownByModel = perModel
        totalWaterML = total
        reading = waterUnits(total)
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
