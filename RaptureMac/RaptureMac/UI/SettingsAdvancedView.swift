import SwiftUI

/// Settings → Advanced: everything technical, for the people who came for it.
/// Nothing here is needed to use the app. Precise words are fine in here.
struct SettingsAdvancedView: View {
    @Environment(AppState.self) private var appState
    @State private var showsAssistants = false

    var body: some View {
        Form {
            formatSection
            AIEngineSettingsSection()
            VideoTranscriptSettingsSection()
            backupSection
            textsSection
            assistantsSection
            FilesAndDetailsSection()
            if AppSupportDirectory.isDebugContainer { debugSection }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showsAssistants) { AssistantsSheet() }
    }

    // MARK: - How notes are saved

    @ViewBuilder
    private var formatSection: some View {
        Section("Save notes as") {
            Picker("Save notes as", selection: appState.settings.binding(for: \.triageMode)) {
                Text("Notes with titles, sorted into folders (Markdown)").tag(TriageMode.full)
                Text("Plain text files, one after the other (.txt)").tag(TriageMode.raw)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if let status = SortingWords.status(appState.triageStatus) {
                SettingStatus(tone: .waiting, text: status)
            }
            if let error = appState.triageLastError {
                SettingStatus(tone: .problem, text: error)
            }
            SettingToggle(
                "Add a guide for AI assistants to an empty notes folder",
                help: "A CLAUDE.md file with starter rules. Folders with files in them are left alone.",
                isOn: seedScaffoldBinding)
        }
    }

    /// Persists the toggle and, when switched on, seeds the *current* folder right away
    /// if it's eligible (empty + no CLAUDE.md). Turning it off only changes the setting.
    private var seedScaffoldBinding: Binding<Bool> {
        Binding(
            get: { appState.settings.settings.seedScaffold },
            set: { newValue in
                appState.settings.update { $0.seedScaffold = newValue }
                if newValue, let folder = appState.settings.settings.outputFolder {
                    OutputFolderScaffold.seedIfEligible(folder: folder)
                }
            }
        )
    }

    // MARK: - Backup

    @ViewBuilder
    private var backupSection: some View {
        Section("Backup") {
            SettingToggle(
                "Warn me when my notes aren't backed up",
                help: "Only for a notes folder kept in Git: warns about changes older than a day that are not committed or pushed. Rapture only looks.",
                isOn: appState.settings.binding(for: \.vaultBackupWarningsEnabled))
            // Shown with or without the switch.
            if let line = BackupHealthPresentation.settingsLine(appState.backupHealth) {
                SettingStatus(tone: line.isWarning ? .problem : line.isHealthy ? .good : .waiting, text: line.text)
            }
        }
    }

    // MARK: - Texts

    @ViewBuilder
    private var textsSection: some View {
        Section("Texts") {
            SettingToggle(
                "Also save green-bubble texts (SMS and RCS)",
                help: "From the people you added in Phone. Apple can't check who sent a green text, so someone could pretend to be them.",
                isOn: appState.settings.binding(for: \.allowSMS))
        }
    }

    // MARK: - Assistants

    @ViewBuilder
    private var assistantsSection: some View {
        Section("AI assistants") {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect an AI assistant to your notes")
                    SettingHelp("Ready-made setups for Claude Code, OpenClaw, Hermes and the command line.")
                }
                Spacer()
                Button("Show…") { showsAssistants = true }
            }
        }
    }

    // MARK: - Debug isolation marker

    /// Only in DEBUG builds, so a tester is never unsure whose data is in play.
    @ViewBuilder
    private var debugSection: some View {
        Section("Debug build") {
            SettingHelp("This copy keeps its own settings and notes in “\(AppSupportDirectory.folderName)”. The installed app's data is untouched.")
        }
    }
}

/// What sorting is doing, when that is worth a line.
enum SortingWords {
    static func status(_ status: TriageStatus) -> String? {
        switch status {
        case .off, .watching: return nil
        case .waitingForFolder: return "Waiting for a notes folder."
        case .waitingForDownload(let count): return "Waiting for iCloud to bring \(NoteWords.count(count, "file", "files"))."
        case .triaging(let done, let total): return "Sorting your notes: \(done) of \(total)."
        }
    }
}

/// The integrations, in their own sheet: long, technical, and for few.
private struct AssistantsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                WindowTitle(
                    "Connect an AI assistant",
                    "Your notes are plain files, so any assistant that reads files can use them. These setups get you started.")
                SettingsIntegrationsView()
            }
            .padding(20)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 600, height: 560)
    }
}
