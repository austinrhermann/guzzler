import AppKit
import SwiftUI

/// The popover's content: the ladder reading as the headline with raw
/// volume beneath, the next-milestone line, the token breakdown by class,
/// energy in Wh, a 14-day sparkline, and the current preset with its
/// L/kWh figure. The uncertainty is on screen, not buried — per
/// CLAUDE.md's non-negotiables, this app should never read as a fact.
struct PopoverView: View {
    @ObservedObject var engine: UsageEngine
    @ObservedObject var settings: AppSettings
    var onOpenSettings: () -> Void
    var onQuit: () -> Void

    @State private var rollups: [DailyRollup] = []

    /// Slider order, shortest to longest — dragging right widens the
    /// window. Same cases/labels as `UsageRange`, just laid out linearly
    /// instead of in a dropdown.
    private let usageRangeSteps: [UsageRange] = [
        .oneHour, .threeHours, .sixHours, .twelveHours,
        .oneDay, .threeDays, .oneWeek, .oneMonth,
        .fourMonths, .sixMonths, .oneYear, .lifetime,
    ]

    private var usageRangeIndexBinding: Binding<Double> {
        Binding(
            get: { Double(usageRangeSteps.firstIndex(of: settings.usageRange) ?? 0) },
            set: { newValue in
                let index = Int(newValue.rounded())
                guard usageRangeSteps.indices.contains(index) else { return }
                settings.usageRange = usageRangeSteps[index]
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            tokenBreakdown
            Divider()
            sparkline
            Divider()
            presetRow
            disclaimer
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 280)
        .task { await loadRollups() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(settings.usageRange.label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(value: usageRangeIndexBinding, in: 0...Double(usageRangeSteps.count - 1), step: 1)
                .controlSize(.small)
                .help("Milestone notifications always track lifetime usage, regardless of this setting.")
                .padding(.bottom, 2)

            Text(engine.reading.text)
                .font(.system(size: 20, weight: .semibold))
            Text(formatVolume(engine.totalWaterML, system: settings.measurementSystem))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(nextMilestone(engine.totalWaterML, system: settings.measurementSystem))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let lastUpdated = engine.lastUpdated {
                Text("Updated \(lastUpdated.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var tokenBreakdown: some View {
        let counts = engine.totalTokenCounts
        return VStack(alignment: .leading, spacing: 3) {
            tokenRow("Input", counts.input)
            tokenRow("Cache write (5m)", counts.cacheWrite5m)
            tokenRow("Cache write (1h)", counts.cacheWrite1h)
            tokenRow("Cache read", counts.cacheRead)
            tokenRow("Output", counts.output)
            HStack {
                Text("Energy").foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.1f Wh", engine.energyWhTotal))
            }
            .font(.caption)
            .padding(.top, 2)
        }
    }

    private func tokenRow(_ label: String, _ value: Int) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value.formatted())
        }
        .font(.caption)
    }

    private var sparkline: some View {
        let preset = settings.preset
        let values = rollups.map { $0.waterML(preset: preset) }
        let maxValue = max(values.max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 4) {
            Text("Last \(rollups.count) days").font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(rollups) { day in
                    let v = day.waterML(preset: preset)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color(nsColor: WaveTuning.waterBot))
                        .frame(width: 12, height: max(2, CGFloat(v / maxValue) * 36))
                }
            }
            .frame(height: 36, alignment: .bottom)
        }
    }

    private var presetRow: some View {
        let preset = settings.preset
        return HStack {
            Text(preset.label).font(.caption)
            Spacer()
            Text(String(format: "%.2f L/kWh", preset.litresPerKwhIT()))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var disclaimer: some View {
        Text("Estimated — accurate to roughly an order of magnitude. Not Anthropic's data.")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        HStack {
            Button("Settings…", action: onOpenSettings)
            Spacer()
            Button("Quit Guzzler", action: onQuit)
        }
        .font(.caption)
    }

    private func loadRollups() async {
        let roots = TranscriptScanner.logRoots(extraRoots: settings.customLogRoots)
        rollups = await Task.detached { UsageStore.dailyRollups(roots: roots) }.value
    }
}
