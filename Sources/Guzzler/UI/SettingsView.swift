import AppKit
import SwiftUI

/// Preset picker, launch at login, refresh interval, custom log paths.
/// (The usage window lives in the popover's dropdown now, not here.)
/// Settings changes are picked up reactively by `UsageEngine` — this view
/// only ever writes to `AppSettings`.
struct SettingsView: View {
    @ObservedObject var settings: AppSettings

    private let presetOrder = ["hyperscale_best", "balanced", "us_fleet", "federal_high", "legacy_pessimistic", "google_calibration"]

    private let waterMathResearchURL = URL(string: "https://github.com/austinrhermann/guzzler/blob/main/reference/waterline/docs/WATER_MATH.md")!

    var body: some View {
        Form {
            Section("Water estimate") {
                Picker("Preset", selection: $settings.presetKey) {
                    ForEach(presetOrder, id: \.self) { key in
                        Text(Presets.all[key]?.label ?? key).tag(key)
                    }
                }
                Text("From best to worst case: Hyperscale best case assumes efficient cooling and a clean grid; Balanced (the default) is a middle-of-the-road estimate; US fleet uses measured industry data; Federal high and Legacy pessimistic are upper bounds; Google calibration back-solves Google's own disclosed figure as a boundary check, not a Claude-specific estimate.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Presets.all[settings.presetKey]?.note ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link("Full derivation & sources ↗", destination: waterMathResearchURL)
                    .font(.caption)
            }

            Section("Units") {
                Picker("Measurement system", selection: $settings.measurementSystem) {
                    ForEach(MeasurementSystem.allCases, id: \.self) { system in
                        Text(system.label).tag(system)
                    }
                }
                Text("The glass / gallon-jug ladder always reads the same way — this only changes the raw volume shown beneath it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Behavior") {
                Toggle("Launch at login", isOn: $settings.launchAtLogin)
                Stepper(value: $settings.refreshIntervalSeconds, in: 10...300, step: 10) {
                    Text("Refresh every \(Int(settings.refreshIntervalSeconds))s")
                }
            }

            Section("Log sources") {
                if settings.customLogPaths.isEmpty {
                    Text("Using the default Claude Code log locations.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(settings.customLogPaths, id: \.self) { path in
                    HStack {
                        Text(path)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            settings.customLogPaths.removeAll { $0 == path }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("Add Folder…", action: addLogPath)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func addLogPath() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !settings.customLogPaths.contains(url.path) {
            settings.customLogPaths.append(url.path)
        }
    }
}
