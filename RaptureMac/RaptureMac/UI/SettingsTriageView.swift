import SwiftUI

/// Settings → Extras: the optional things Rapture can do with a note, one
/// switch each. Everything behind them that is technical (engines, keys, file
/// format, video transcripts) is in Advanced.
struct SettingsTriageView: View {
    @Environment(AppState.self) private var appState

    private var plainText: Bool { appState.settings.settings.triageMode == .raw }

    var body: some View {
        Form {
            if plainText {
                Section {
                    HStack(alignment: .firstTextBaseline) {
                        SettingHelp("Your notes are saved as plain text files, so better titles and links are off. You can change that in Advanced.")
                        Spacer()
                        Button("Open Advanced") { appState.settingsTab = .advanced }
                    }
                }
            }
            AITriageSettingsSection()
                .disabled(plainText)
            LinkEnrichmentSettingsSection()
                .disabled(plainText)
            HandoffSettingsSection()
        }
        .formStyle(.grouped)
    }
}
