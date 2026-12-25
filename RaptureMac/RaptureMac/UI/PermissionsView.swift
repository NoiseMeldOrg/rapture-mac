import AppKit
import SwiftUI

/// Help for the two permissions, one at a time: Full Disk Access when that is
/// what's missing, otherwise the Messages replies. "Fix This…" in the menu
/// opens it. A new user meets Full Disk Access inside setup instead.
struct PermissionsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismissWindow) private var dismissWindow

    @State private var openedSettings = false
    @State private var offersReopen = false

    var body: some View {
        Group {
            if appState.permissionState == .fullDiskAccessRequired {
                fullDiskAccess
            } else {
                replies
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { appState.openGuides.insert(.permission) }
        .onDisappear { appState.openGuides.remove(.permission) }
        .onChange(of: appState.permissionState) { _, newValue in
            if newValue == .ok || newValue == .notNeeded, appState.automationPermissionState != .required {
                dismissWindow(id: "permissions")
            }
        }
    }

    // MARK: - Full Disk Access

    private var fullDiskAccess: some View {
        VStack(alignment: .leading, spacing: 20) {
            WindowTitle(
                "Rapture can't read your Messages",
                "Notes you text yourself are not being saved. Turn on Full Disk Access and they are again."
            )
            FullDiskAccessGuide(openedSettings: $openedSettings, offersReopen: $offersReopen)
            HStack {
                Button("I Only Use the iPhone App") {
                    SetupFlow.setReadMessages(false, appState: appState)
                    dismissWindow(id: "permissions")
                }
                .help("Rapture stops reading Messages and stops asking. You can turn it on again in Settings.")
                Spacer()
                Button("Not Now") { dismissWindow(id: "permissions") }
                    .keyboardShortcut(.cancelAction)
                if offersReopen {
                    Button("Reopen Rapture") { AppRelauncher.relaunch() }
                }
                Button("Open System Settings") {
                    FullDiskAccessGuide.openSystemSettings()
                    openedSettings = true
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - Replies in Messages

    private var replies: some View {
        VStack(alignment: .leading, spacing: 20) {
            WindowTitle(
                "Let Rapture text you back",
                "Your notes are being saved. Only the “✅ Saved” replies are blocked, because your Mac doesn't let Rapture use Messages."
            )
            VStack(alignment: .leading, spacing: 8) {
                Label("Click **Open System Settings** below.", systemImage: "1.circle.fill")
                Label("Under **Rapture**, turn on **Messages**.", systemImage: "2.circle.fill")
                Label("The next reply goes through, and this warning goes away.", systemImage: "3.circle.fill")
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("I Don't Want Replies") {
                    appState.settings.update { $0.replyMode = .off }
                    appState.automationPermissionState = .unknown
                    appState.clearError(source: .reply)
                    dismissWindow(id: "permissions")
                }
                Spacer()
                Button("Not Now") { dismissWindow(id: "permissions") }
                    .keyboardShortcut(.cancelAction)
                Button("Open System Settings") {
                    NSWorkspace.shared.open(SystemSettingsPage.automation)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// The title and one or two sentences at the top of a window or setup step.
struct WindowTitle: View {
    let title: String
    let detail: String?

    init(_ title: String, _ detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.title2)
                .fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
