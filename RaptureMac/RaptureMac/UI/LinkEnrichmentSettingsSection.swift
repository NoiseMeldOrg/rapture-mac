import AppKit
import SwiftUI

/// Settings → Extras → links: one switch, one line that says what is fetched,
/// and the last quiet failure. Independent of the AI switch: a plain settings
/// bind (no enable flow: no permission, no key, nothing to verify).
struct LinkEnrichmentSettingsSection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Section("Links") {
            SettingToggle(
                "Save the text of the links I send",
                help: "The words of a YouTube video, an article or a public post. Rapture visits the link to get them.",
                isOn: appState.settings.binding(for: \.linkEnrichmentEnabled))
            if appState.settings.settings.linkEnrichmentEnabled,
               let error = appState.enrichmentLastError {
                SettingStatus(tone: .problem, text: error)
            }
        }
    }
}

/// Settings → Advanced → video transcripts: hands a video link to the user's
/// own Claude Code, in a folder they choose (see `TranscriptDispatch/`). Means
/// something only while links are on. "Not set" and "not found" are said here
/// plainly instead of the feature going quiet.
struct VideoTranscriptSettingsSection: View {
    @Environment(AppState.self) private var appState
    @Environment(TranscriptDispatchService.self) private var transcriptDispatch

    /// The last disk check of the pipeline folder, with the setting it was
    /// made for (so a stale result is never shown against a new path).
    @State private var checkedPipelineFolder: (setting: String?, status: TranscriptDispatch.PipelineFolderStatus)?

    private var linksOn: Bool { appState.settings.settings.linkEnrichmentEnabled }

    var body: some View {
        Section {
            Toggle("Transcribe YouTube videos", isOn: appState.settings.binding(for: \.autoTranscribeYouTube))
                .disabled(!linksOn)
            Toggle("Transcribe Facebook and X videos", isOn: appState.settings.binding(for: \.autoTranscribeSocialVideos))
                .disabled(!linksOn)
            if !linksOn {
                SettingHelp("Turn on links in Extras first.")
            } else if autoTranscribeAnything {
                pipelineFolderRow
                pipelineFolderStatusLine
                if let error = appState.transcriptDispatchLastError {
                    SettingStatus(tone: .problem, text: error)
                }
                if failedDispatchCount > 0 {
                    Button("Try \(NoteWords.count(failedDispatchCount, "Failed Video", "Failed Videos")) Again") {
                        transcriptDispatch.retryFailed()
                    }
                }
            }
        } header: {
            Text("Video transcripts with Claude Code")
        } footer: {
            SettingHelp("For people with their own transcript setup. Rapture starts Claude Code in the folder you choose, one video at a time, under your own Claude account.")
        }
    }

    // MARK: - Pipeline folder

    private var pipelineFolderSetting: String? {
        appState.settings.settings.transcriptPipelineFolder
    }

    /// Not set needs no disk check, so it shows at once. Otherwise the last
    /// check for this exact setting, or nil for the instant before it lands.
    private var pipelineFolderStatus: TranscriptDispatch.PipelineFolderStatus? {
        guard TranscriptDispatch.pipelineFolderURL(fromSetting: pipelineFolderSetting) != nil else { return .notSet }
        guard let checked = checkedPipelineFolder, checked.setting == pipelineFolderSetting else { return nil }
        return checked.status
    }

    private var pipelineFolderDisplay: String {
        guard let url = TranscriptDispatch.pipelineFolderURL(fromSetting: pipelineFolderSetting) else {
            return "None yet"
        }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }

    @ViewBuilder
    private var pipelineFolderRow: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Transcript folder")
                Text(pipelineFolderDisplay)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Choose…") { pickPipelineFolder() }
        }
        // On this one row (not the Section, where a modifier can fan out to
        // every row). Re-checks while Settings is open: a folder that is
        // moved, or a drive that is plugged back in, shows without reopening
        // the window. The disk check stays off the main actor.
        .task(id: pipelineFolderSetting) {
            let setting = pipelineFolderSetting
            while !Task.isCancelled {
                let status = await Task.detached(priority: .utility) {
                    TranscriptDispatch.pipelineFolderStatus(setting: setting)
                }.value
                if Task.isCancelled { break }
                checkedPipelineFolder = (setting, status)
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    @ViewBuilder
    private var pipelineFolderStatusLine: some View {
        switch pipelineFolderStatus {
        case .notSet:
            SettingStatus(tone: .waiting, text: "Nothing is transcribed until you choose a folder.")
        case .missing:
            // The path is on the row above; it is not repeated here.
            SettingStatus(tone: .problem, text: "That folder isn't there any more. Nothing is transcribed until it is back or you choose another.")
        case .ready:
            SettingStatus(tone: .good, text: "Ready.")
        case nil:
            EmptyView()
        }
    }

    /// Folders only. The app is unsandboxed, so the plain path is stored — no
    /// security-scoped bookmark. Takes effect at the next dispatch, no restart.
    private func pickPipelineFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        panel.message = "Choose the folder Claude Code should run in."
        if case .ready(let current) = TranscriptDispatch.pipelineFolderStatus(setting: pipelineFolderSetting) {
            panel.directoryURL = current
        }
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            appState.settings.update { $0.transcriptPipelineFolder = url.path }
        }
    }

    /// The folder row and status show while either toggle is on.
    private var autoTranscribeAnything: Bool {
        let settings = appState.settings.settings
        return settings.autoTranscribeYouTube || settings.autoTranscribeSocialVideos
    }

    private var failedDispatchCount: Int {
        appState.state.state.transcriptDispatchRecords.filter { $0.status == .failed }.count
    }
}
