import AppKit
import SwiftUI

/// Settings → Extras → better titles and sorting: the one AI switch (off by
/// default) and one line that says what it is doing and where the words go.
/// The switch stays on only when an engine would actually run
/// (`AITriageEnableFlow`); switching it off always works.
struct AITriageSettingsSection: View {
    @Environment(AppState.self) private var appState
    @Environment(AITriageService.self) private var aiTriage

    var body: some View {
        Section("Titles and sorting") {
            SettingToggle(
                "Give my notes better titles and sort them",
                help: "Sorts them into Tasks, Ideas and Journal. Your own words stay in the note.",
                isOn: toggleBinding)
            // With plain text files the switch does nothing, so its state
            // would only confuse. The line above the sections says why.
            if appState.settings.settings.triageMode == .full {
                if let status = AIWords.status(appState.aiEngineStatus) {
                    SettingStatus(tone: status.tone, text: status.text)
                }
                if let error = AIWords.problem(appState.aiLastError, status: appState.aiEngineStatus) {
                    SettingStatus(tone: .problem, text: error)
                }
                if case .unavailable(let reason) = appState.aiEngineStatus {
                    HStack {
                        if reason.contains(AIWords.appleIntelligenceOff) {
                            Button("Open System Settings") { NSWorkspace.shared.open(SystemSettingsPage.appleIntelligence) }
                        }
                        Button("Use Claude Instead…") { appState.settingsTab = .advanced }
                    }
                }
            }
        }
        .onAppear { aiTriage.refreshStatus() }
    }

    private var toggleBinding: Binding<Bool> {
        Binding(
            get: { appState.settings.settings.aiTriageEnabled },
            set: { newValue in
                guard newValue else {
                    appState.settings.update { $0.aiTriageEnabled = false }
                    appState.aiLastError = nil
                    aiTriage.refreshStatus()
                    return
                }
                let result = AITriageEnableFlow.enable(service: aiTriage)
                if result.enabled {
                    appState.settings.update { $0.aiTriageEnabled = true }
                    appState.aiLastError = nil
                } else if let error = result.error {
                    appState.aiLastError = error
                }
                appState.aiEngineStatus = result.status
            }
        )
    }
}

/// The AI's state in one line, the same in Extras and Advanced.
enum AIWords {
    nonisolated static let appleIntelligenceOff =
        "Apple Intelligence is turned off. Turn it on in System Settings > Apple Intelligence & Siri."

    static func status(_ status: AIEngineStatus) -> (tone: SettingStatus.Tone, text: String)? {
        switch status {
        case .off:
            return nil
        case .active(.apple):
            return (.good, "Working, with Apple Intelligence. Your notes stay on this Mac.")
        case .active(.anthropic):
            return (.good, "Working, with Claude and your key. The words of each note are sent to Anthropic.")
        case .unavailable(let reason):
            return (.problem, "\(reason) Your notes are still saved.")
        }
    }

    /// The last problem, unless the status line already says the same thing.
    static func problem(_ error: String?, status: AIEngineStatus) -> String? {
        if case .unavailable = status { return nil }
        return error
    }
}

/// Settings → Advanced → AI: which AI does it, and the Anthropic API key
/// (Keychain-backed; never shown again, never in a settings file).
struct AIEngineSettingsSection: View {
    @Environment(AppState.self) private var appState
    @Environment(AITriageService.self) private var aiTriage

    @State private var keyDraft = ""
    @State private var keyProblem: String?
    /// Cleared on save/remove: a focused empty SecureField hides its placeholder
    /// on macOS, so leaving focus in the field after Save shows a blank field with
    /// a cursor instead of the "Key saved" confirmation (dogfood papercut,
    /// v1.0.98 release validation).
    @FocusState private var keyFieldFocused: Bool

    private var hasStoredKey: Bool { appState.credentials.anthropicAPIKey()?.isEmpty == false }

    var body: some View {
        Section {
            Picker("Use", selection: settingBinding(\.aiEnginePreference)) {
                Text("Apple Intelligence (free, on this Mac)").tag(AIEnginePreference.appleFirst)
                Text("Claude, with my own API key").tag(AIEnginePreference.claude)
            }
            Picker("Claude model", selection: settingBinding(\.claudeModel)) {
                ForEach(ClaudeModel.allCases, id: \.self) { model in
                    Text(model.displayName).tag(model)
                }
            }
            SettingHelp(appState.settings.settings.claudeModel.note)
            HStack {
                SecureField("Anthropic API key", text: $keyDraft, prompt: Text(hasStoredKey ? "Key saved" : "Paste your key"))
                    .textContentType(.password)
                    .focused($keyFieldFocused)
                    .onSubmit(saveKey)
                Button("Save") { saveKey() }
                    .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                if hasStoredKey {
                    Button("Remove") { removeKey() }
                }
            }
            if let keyProblem {
                SettingStatus(tone: .problem, text: keyProblem)
            }
            if let status = AIWords.status(appState.aiEngineStatus) {
                SettingStatus(tone: status.tone, text: status.text)
            }
        } header: {
            Text("AI for titles and sorting")
        } footer: {
            SettingHelp("Claude is used when you pick it, or when Apple Intelligence isn't available and a key is saved. The key is kept in your Mac's Keychain. Get one at console.anthropic.com.")
        }
        .onAppear { aiTriage.refreshStatus() }
    }

    /// Writes a setting and re-resolves the engine, so the status line
    /// updates at once.
    private func settingBinding<T>(_ keyPath: WritableKeyPath<Settings, T>) -> Binding<T> {
        Binding(
            get: { appState.settings.settings[keyPath: keyPath] },
            set: { newValue in
                appState.settings.update { $0[keyPath: keyPath] = newValue }
                aiTriage.refreshStatus()
            }
        )
    }

    private func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            try appState.credentials.setAnthropicAPIKey(key)
            keyDraft = ""
            keyFieldFocused = false
            keyProblem = nil
            aiTriage.noteKeySaved()
        } catch {
            keyProblem = "The key wasn't saved. \(NoteWords.sentence(error.localizedDescription))"
        }
    }

    private func removeKey() {
        do {
            try appState.credentials.setAnthropicAPIKey(nil)
            keyDraft = ""
            keyFieldFocused = false
            keyProblem = nil
            aiTriage.refreshStatus()
        } catch {
            keyProblem = "The key wasn't removed. \(NoteWords.sentence(error.localizedDescription))"
        }
    }
}
