import Foundation

/// The `--json` CLI companion (M6) — composes with Claude Code statuslines
/// or any script that wants the current water reading without opening the
/// app. `--range all` (the default) does a full transcript scan, the same
/// basis used for M1's acceptance diff against
/// `reference/waterline/prototype/waterline.py --range all --json --no-ledger`.
/// `--range lifetime` uses the same persisted ledger the app itself reads.
enum CLI {
    static let supportedRanges = ["today", "session", "week", "month", "all", "lifetime"]

    /// Returns true if `arguments` requested `--json` and this handled it
    /// (the caller should exit without starting the GUI app).
    @discardableResult
    static func run(arguments: [String]) -> Bool {
        guard arguments.contains("--json") else { return false }

        let range = value(for: "--range", in: arguments) ?? "all"
        guard supportedRanges.contains(range) else {
            FileHandle.standardError.write(Data("--range must be one of: \(supportedRanges.joined(separator: ", "))\n".utf8))
            exit(1)
        }
        let presetKey = value(for: "--preset", in: arguments) ?? Presets.defaultKey
        let preset = Presets.all[presetKey] ?? Presets.default
        let unitsArg = value(for: "--units", in: arguments) ?? MeasurementSystem.metric.rawValue
        guard let units = MeasurementSystem(rawValue: unitsArg) else {
            let allowed = MeasurementSystem.allCases.map(\.rawValue).joined(separator: ", ")
            FileHandle.standardError.write(Data("--units must be one of: \(allowed)\n".utf8))
            exit(1)
        }

        print(payload(range: range, preset: preset, units: units))
        return true
    }

    private static func value(for flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private static func cutoff(for range: String, now: Date, calendar: Calendar) -> Date? {
        switch range {
        case "today": return calendar.startOfDay(for: now)
        case "session": return calendar.date(byAdding: .hour, value: -5, to: now)
        case "week": return calendar.date(byAdding: .day, value: -7, to: now)
        case "month": return calendar.date(byAdding: .day, value: -30, to: now)
        default: return nil // all, lifetime
        }
    }

    private static func payload(range: String, preset: Preset, units: MeasurementSystem) -> String {
        let now = Date()
        let roots = TranscriptScanner.logRoots()

        var tokensByModel: [String: TokenCounts] = [:]
        var requests = 0
        var firstEvent: Date?
        var lastEvent: Date?

        if range == "lifetime" {
            let ledger = (try? LifetimeLedgerUpdater.updateLedger(forRoots: roots, ledgerPath: LedgerStore.resolvedPath())) ?? .empty()
            tokensByModel = ledger.tokensByModel
            requests = ledger.requests
            firstEvent = ledger.firstEvent
            lastEvent = ledger.lastEvent
        } else {
            let cut = cutoff(for: range, now: now, calendar: .current)
            for event in TranscriptScanner.iterEvents(roots: roots) where cut == nil || event.ts >= cut! {
                tokensByModel[event.modelClass, default: TokenCounts()] += event.counts
                requests += 1
                if firstEvent == nil || event.ts < firstEvent! { firstEvent = event.ts }
                if lastEvent == nil || event.ts > lastEvent! { lastEvent = event.ts }
            }
        }

        var totalCounts = TokenCounts()
        var totalWaterML = 0.0
        var totalEnergyWh = 0.0
        var byModel: [String: Any] = [:]

        for (modelClass, counts) in tokensByModel {
            totalCounts = totalCounts + counts
            let breakdown = WaterModel.waterBreakdown(counts, modelClass: modelClass, preset: preset)
            totalWaterML += breakdown.waterMLTotal
            totalEnergyWh += breakdown.energyWhIT
            byModel[modelClass] = [
                "tokens": tokenDict(counts),
                "water_ml": breakdown.waterMLTotal,
            ]
        }

        let reading = waterUnits(totalWaterML, system: units)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var result: [String: Any] = [
            "schema": "guzzler/v1",
            "generated_at": iso.string(from: now),
            "range": range,
            "preset": preset.key,
            "units": units.rawValue,
            "water_ml": totalWaterML,
            "water_display": formatVolume(totalWaterML, system: units),
            "unit": [
                "text": reading.text,
                "count": reading.count,
                "unit": reading.unit?.key ?? NSNull(),
                "tier": reading.tier,
                "fraction": reading.fraction,
                "multiplier": reading.multiplier ?? NSNull(),
                "menu_bar_text": reading.menuBarText(),
            ],
            "energy_wh_it": totalEnergyWh,
            "requests": requests,
            "tokens": tokenDict(totalCounts),
            "tokens_total": totalCounts.total(),
            "by_model": byModel,
        ]
        if let firstEvent { result["first_event"] = iso.string(from: firstEvent) }
        if let lastEvent { result["last_event"] = iso.string(from: lastEvent) }

        guard let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private static func tokenDict(_ counts: TokenCounts) -> [String: Int] {
        [
            "input": counts.input,
            "cache_write_5m": counts.cacheWrite5m,
            "cache_write_1h": counts.cacheWrite1h,
            "cache_read": counts.cacheRead,
            "output": counts.output,
        ]
    }
}
