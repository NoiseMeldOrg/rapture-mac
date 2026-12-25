import SwiftUI

/// Everything between the phone and this Mac: which notes are saved, whether
/// that works, the reply, and other people whose texts are saved too.
struct SettingsPhoneView: View {
    @Environment(AppState.self) private var appState

    private var settings: Settings { appState.settings.settings }

    static let messagesOff = "Off, for texts from other people too. When you turn it on again, Rapture also saves the texts sent in between."

    var body: some View {
        Form {
            sourcesSection
            repliesSection
            SettingsAllowlistView()
                .disabled(!settings.readMessages)
        }
        .formStyle(.grouped)
        .onChange(of: settings.replyMode) { _, newValue in
            // "Never" means a blocked Messages permission no longer matters.
            if newValue == .off {
                if appState.automationPermissionState == .required {
                    appState.automationPermissionState = .unknown
                }
                appState.clearError(source: .reply)
            }
        }
    }

    // MARK: - Where notes come from

    @ViewBuilder
    private var sourcesSection: some View {
        Section("Save notes from") {
            SettingToggle(
                "Texts I send myself",
                help: "“Hey Siri, text me…” works even while your iPhone is locked.",
                isOn: appState.settings.binding(for: \.readMessages))
            if settings.readMessages {
                switch appState.permissionState {
                case .ok:
                    SettingStatus(tone: .good, text: "Working.")
                case .fullDiskAccessRequired:
                    HStack(alignment: .firstTextBaseline) {
                        SettingStatus(tone: .problem, text: "Rapture can't read your Messages.")
                        Spacer()
                        FixButton(fix: .fullDiskAccess)
                    }
                case .unknown, .notNeeded:
                    EmptyView()
                }
            } else {
                SettingStatus(tone: .waiting, text: Self.messagesOff)
            }

            SettingToggle(
                "The Rapture app on my iPhone",
                help: "On your iPhone, open Rapture, then Settings > Destinations, and turn on Rapture Mac.",
                isOn: appState.settings.binding(for: \.relayEnabled))
            let relay = RelayWords.status(appState.relayStatus, notes: appState.iPhoneNotes)
            SettingStatus(tone: relay.tone, text: relay.text)
            if let error = appState.relayLastError {
                SettingStatus(tone: .problem, text: error)
            }
        }
    }

    // MARK: - Replies

    @ViewBuilder
    private var repliesSection: some View {
        Section {
            Picker("Text me “✅ Saved”", selection: appState.settings.binding(for: \.replyMode)) {
                Text("After every note").tag(ReplyMode.all)
                Text("Only when a note can't be saved").tag(ReplyMode.errorsOnly)
                Text("Never").tag(ReplyMode.off)
            }
            .disabled(!settings.readMessages)
            if appState.automationPermissionState == .required, settings.replyMode != .off {
                HStack(alignment: .firstTextBaseline) {
                    SettingStatus(tone: .problem, text: "Your Mac is blocking the replies.")
                    Spacer()
                    FixButton(fix: .allowReplies)
                }
            }
        } footer: {
            SettingHelp("Rapture answers in the same conversation. Notes from the iPhone app get no reply.")
        }
    }
}

/// What the iPhone app's side of things is doing, in one line.
enum RelayWords {
    static func status(_ status: RelayStatus, notes: MenuBarStatus.IPhoneNotes) -> (tone: SettingStatus.Tone, text: String) {
        switch notes {
        case .fine: break
        case .stuck(let minutes): return (.problem, "A note hasn't arrived. \(MenuBarStatus.stuckInICloud(minutes: minutes))")
        case .cannotArrive: return (.problem, "Notes from your iPhone can't reach this Mac. \(MenuBarStatus.turnOnICloudDrive)")
        }
        switch status {
        case .off:
            return (.waiting, "Off. Notes from the iPhone app wait in iCloud until you turn this on.")
        case .waitingForFolder:
            return (.waiting, "Ready. The first note from your iPhone hasn't arrived yet.")
        case .watching:
            return (.good, "Working.")
        case .waitingForDownload(let count):
            return (.waiting, "\(NoteWords.count(count, "note is", "notes are")) on the way from iCloud.")
        }
    }
}
