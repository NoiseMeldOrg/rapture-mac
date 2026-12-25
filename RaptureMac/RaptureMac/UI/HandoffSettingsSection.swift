import AppKit
import SwiftUI

/// Settings → Extras → "Reminders and appointments": the two independent
/// handoff toggles (off by default), target pickers shown while enabled, and
/// the last handoff error. Enabling a toggle drives the pre-prompt
/// → TCC request flow (`HandoffEnableFlow`); the toggle only persists ON after
/// the grant lands, so there's no optimistic flicker.
struct HandoffSettingsSection: View {
    @Environment(AppState.self) private var appState

    @State private var reminderTargets: [HandoffTarget] = []
    @State private var calendarTargets: [HandoffTarget] = []

    var body: some View {
        Section {
            SettingToggle(
                "Make a reminder when I say “remind me to…”",
                help: "The note is saved too.",
                isOn: toggleBinding(for: .reminder, keyPath: \.remindersHandoffEnabled)
            )
            if appState.settings.settings.remindersHandoffEnabled {
                targetPicker(
                    label: "Add them to",
                    defaultLabel: "My usual list",
                    targets: reminderTargets,
                    selection: appState.settings.binding(for: \.remindersListID)
                )
            }

            SettingToggle(
                "Put appointments in my calendar",
                help: "When a note names a day and a time, Rapture adds it to your calendar for one hour.",
                isOn: toggleBinding(for: .event, keyPath: \.calendarHandoffEnabled)
            )
            if appState.settings.settings.calendarHandoffEnabled {
                targetPicker(
                    label: "Add them to",
                    defaultLabel: "My usual calendar",
                    targets: calendarTargets,
                    selection: appState.settings.binding(for: \.calendarID)
                )
            }

            if let error = appState.handoffLastError {
                SettingStatus(tone: .problem, text: error)
                if let kind = blockedKind {
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(HandoffPrompt.settingsURL(for: kind))
                    }
                }
            }
        } header: {
            Text("Reminders and appointments")
        } footer: {
            SettingHelp("You can undo each one in Activity.")
        }
        .onAppear { loadTargets() }
    }

    /// Which of the two the shown problem is about, when macOS blocks it.
    private var blockedKind: HandoffKind? {
        [HandoffKind.reminder, .event].first { appState.handoffLastError == HandoffEnableFlow.notAllowed($0) }
    }

    @ViewBuilder
    private func targetPicker(
        label: String,
        defaultLabel: String,
        targets: [HandoffTarget],
        selection: Binding<String?>
    ) -> some View {
        Picker(label, selection: selection) {
            Text(defaultLabel).tag(String?.none)
            ForEach(targets) { target in
                Text(target.title).tag(String?.some(target.id))
            }
            // A stored ID whose list/calendar no longer exists still renders
            // (creation falls back to the system default either way).
            if let current = selection.wrappedValue, !targets.contains(where: { $0.id == current }) {
                Text("Gone (uses the usual one)").tag(String?.some(current))
            }
        }
    }

    private func toggleBinding(
        for kind: HandoffKind,
        keyPath: WritableKeyPath<Settings, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { appState.settings.settings[keyPath: keyPath] },
            set: { newValue in
                guard newValue else {
                    appState.settings.update { $0[keyPath: keyPath] = false }
                    return
                }
                // The getter keeps reporting false until the grant lands, so
                // the visual toggle doesn't flick on optimistically.
                Task { @MainActor in
                    let result = await HandoffEnableFlow.enable(
                        kind: kind,
                        client: appState.eventKit,
                        prePrompt: { HandoffPrompt.showPrePrompt(kind: kind) == .proceed },
                        showDenied: { HandoffPrompt.showDenied(kind: kind) }
                    )
                    if result.enabled {
                        appState.settings.update { $0[keyPath: keyPath] = true }
                        appState.handoffLastError = nil
                        loadTargets()
                    } else if let error = result.error {
                        appState.handoffLastError = error
                    }
                }
            }
        )
    }

    /// Lists load only while the toggle is on AND access is granted — the
    /// Settings window opening must never touch EventKit otherwise.
    private func loadTargets() {
        let settings = appState.settings.settings
        if settings.remindersHandoffEnabled,
           appState.eventKit.authorizationStatus(for: .reminder) == .authorized {
            reminderTargets = appState.eventKit.targets(for: .reminder)
        }
        if settings.calendarHandoffEnabled,
           appState.eventKit.authorizationStatus(for: .event) == .authorized {
            calendarTargets = appState.eventKit.targets(for: .event)
        }
    }
}
