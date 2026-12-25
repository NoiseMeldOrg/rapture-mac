import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What everybody needs: where notes are saved, opening at login, updates,
/// and setup again.
struct SettingsGeneralView: View {
    @Environment(AppState.self) private var appState
    @Environment(UpdaterController.self) private var updater
    @Environment(\.openWindow) private var openWindow

    @State private var folderDropTargeted = false
    /// Vaults and sync folders on this Mac, re-read while Settings is open.
    @State private var detected: [DetectedDestination] = []

    var body: some View {
        Form {
            notesFolderSection
            Section { LoginToggle() }
            UpdatesSection(updater: updater)
            setupSection
        }
        .formStyle(.grouped)
    }

    // MARK: - Where notes are saved

    @ViewBuilder
    private var notesFolderSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder?.lastPathComponent ?? "No folder yet")
                    SettingHelp(folder.map { FolderWords.place(of: $0).capitalizedFirst } ?? "Pick one, or finish setup.")
                }
                Spacer()
                if let folder {
                    Button("Open") { NSWorkspace.shared.open(folder) }
                }
                changeMenu
            }
            .help(folder?.path(percentEncoded: false) ?? "")
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(folderDropTargeted ? Color.accentColor : .clear, lineWidth: 2)
                    .padding(-6)
            )
            .onDrop(of: [.fileURL], isTargeted: $folderDropTargeted, perform: handleDrop)

            relocationStatusView
            if appState.destinationOffline {
                SettingStatus(
                    tone: .problem,
                    text: "Its drive isn't connected. \(MenuBarStatus.offlineDetail(queuedCount: appState.queuedCaptureCount))")
            }
            if offersVault, let vault = detected.first(where: { $0.isVault && $0.reachable }) {
                // Permanent and quiet: survives dismissing the menu's offer.
                SettingHelp("You use Obsidian. Click Change to save your notes in “\(vault.name)”.")
            }
        } header: {
            Text("Your notes are saved in")
        } footer: {
            SettingHelp("Rapture asks before it moves any notes.")
        }
    }

    private var folder: URL? { appState.settings.settings.outputFolder }

    private var offersVault: Bool {
        DestinationNudge.isDefault(folder, defaultFolder: AppSupportDirectory.defaultOutputFolder)
    }

    @ViewBuilder
    private var relocationStatusView: some View {
        switch appState.relocationStatus {
        case .inProgress:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                SettingHelp("Moving your notes…")
            }
        case .failed(let message):
            SettingStatus(tone: .problem, text: message)
        case .idle:
            EmptyView()
        }
    }

    /// Detected vaults first, then sync folders, then the default, then any
    /// folder. A vault on a disconnected drive is listed but can't be picked.
    @ViewBuilder
    private var changeMenu: some View {
        Menu("Change…") {
            let vaults = detected.filter(\.isVault)
            let syncRoots = detected.filter { !$0.isVault }
            if !vaults.isEmpty {
                Section("Obsidian") {
                    ForEach(vaults) { vault in
                        Button(vault.reachable ? vault.name : "\(vault.name) (drive not connected)") {
                            choose(vault.path)
                        }
                        .disabled(!vault.reachable)
                    }
                }
            }
            if !syncRoots.isEmpty {
                Section("Synced Folders") {
                    ForEach(syncRoots) { root in
                        Button(root.label) { choose(root.path) }
                    }
                }
            }
            Section {
                Button("\(AppSupportDirectory.defaultOutputFolder.lastPathComponent), in Documents") {
                    choose(AppSupportDirectory.defaultOutputFolder)
                }
                Button("Choose Another Folder…") { pickFolder() }
            }
        }
        .fixedSize()
        .task {
            // Re-read while Settings is open: a vault added or a drive
            // plugged in shows up without reopening the window.
            while !Task.isCancelled {
                detected = await Task.detached(priority: .utility) { DestinationDetector.detect() }.value
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func choose(_ url: URL) {
        Task { await DestinationChangeFlow.change(to: url, appState: appState) }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        if let current = appState.settings.settings.outputFolder {
            panel.directoryURL = current
        }
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            choose(url)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return }
            Task { @MainActor in
                await DestinationChangeFlow.change(to: url, appState: appState)
            }
        }
        return true
    }

    // MARK: - Setup again

    @ViewBuilder
    private var setupSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Need a hand?")
                    SettingHelp("Go through the first steps again. Your notes and settings stay as they are.")
                }
                Spacer()
                Button("Run Setup Again…") {
                    SetupFlow.runAgain(appState: appState)
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "setup")
                }
            }
        }
    }
}

extension String {
    /// "in Documents" → "In Documents". Leaves the rest alone.
    nonisolated var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}
