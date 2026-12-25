import AppKit
import SwiftUI

/// Version and updates, in Settings → General.
struct UpdatesSection: View {
    let updater: UpdaterController

    var body: some View {
        Section {
            UpdateLine(updater: updater, style: .settings)
            if updater.isConfigured {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.automaticallyChecksForUpdates = $0 }
                ))
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rapture \(AppVersion.short)")
                    SettingHelp(updater.isConfigured ? lastCheckedLine : "This copy was built by hand and doesn't update itself.")
                }
                Spacer()
                if updater.isConfigured {
                    Button("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates || updater.updates.phase != .idle)
                }
            }
        }
    }

    private var lastCheckedLine: String {
        guard let date = updater.lastUpdateCheckDate else { return "Not checked yet." }
        return "Last checked \(date.formatted(date: .abbreviated, time: .shortened))."
    }
}

enum AppVersion {
    static var short: String { info("CFBundleShortVersionString") }
    static var full: String { "\(short) (build \(info("CFBundleVersion")))" }

    private static func info(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "?"
    }
}

/// Where the app keeps its files, the raw text of the current problem, and
/// the source code, at the end of Settings → Advanced.
struct FilesAndDetailsSection: View {
    @Environment(AppState.self) private var appState

    private static let repoURL = URL(string: "https://github.com/NoiseMeldOrg/rapture-mac")!

    var body: some View {
        Section("About this copy") {
            DisclosureGroup("Files and problem details") {
                VStack(alignment: .leading, spacing: 6) {
                    row("Version", value: AppVersion.full)
                    row("Notes folder", value: appState.settings.settings.outputFolder?.path(percentEncoded: false) ?? "None")
                    row("Settings", value: filePath("settings.json"))
                    row("State", value: filePath("state.json"))
                    row("Activity", value: filePath(ActivityLog.fileName))
                    Divider()
                    if let error = appState.newestError {
                        row("Problem", value: error.message)
                        if let technical = error.technical { row("Details", value: technical) }
                        row("When", value: error.at.formatted(date: .abbreviated, time: .shortened))
                    } else {
                        SettingHelp("No problems right now.")
                    }
                }
                .padding(.top, 4)
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open source")
                    SettingHelp("Apache 2.0 license. Anyone can read the code and suggest changes.")
                }
                Spacer()
                Button("Open on GitHub") { NSWorkspace.shared.open(Self.repoURL) }
            }
        }
    }

    @ViewBuilder
    private func row(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 90, alignment: .leading)
            Text(value)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func filePath(_ name: String) -> String {
        (try? AppSupportDirectory.url().appendingPathComponent(name).path(percentEncoded: false)) ?? "Unknown"
    }
}
