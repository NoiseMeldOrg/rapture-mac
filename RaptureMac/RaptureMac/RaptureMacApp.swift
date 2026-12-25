import AppKit
import SwiftUI

@main
struct RaptureMacApp: App {
    // DEBUG builds run against isolated Application Support + notes containers
    // (see AppSupportDirectory); the title marker makes it obvious which build is driven.
    static let settingsWindowTitle = AppSupportDirectory.isDebugContainer ? "Settings (Debug)" : "Settings"

    @State private var appState: AppState
    @State private var pipeline: Pipeline
    @State private var updater: UpdaterController

    init() {
        let state = AppState()
        _appState = State(wrappedValue: state)
        _pipeline = State(wrappedValue: Pipeline(appState: state))
        _updater = State(wrappedValue: UpdaterController())
    }

    var body: some Scene {
        // Primary surface. Declared first so it serves as the "main scene" and the two Windows
        // below stay closed until explicitly invoked via openWindow(id:).
        MenuBarExtra {
            MenuBarView()
                .environment(appState)
        } label: {
            MenuBarLabel(
                start: { await pipeline.start() },
                applyMessagesSetting: { await pipeline.applyMessagesSetting() }
            )
            .environment(appState)
        }
        .menuBarExtraStyle(.window)

        Window("Rapture", id: "permissions") {
            PermissionsView()
                .environment(appState)
                .frame(minWidth: 480, minHeight: 320)
                .task {
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .windowResizability(.contentSize)

        Window("Set Up Rapture", id: "setup") {
            SetupView()
                .environment(appState)
        }
        .windowResizability(.contentSize)

        Window("Activity", id: "activity") {
            ActivityView()
                .environment(appState)
        }

        Window(Self.settingsWindowTitle, id: "settings") {
            SettingsView()
                .environment(appState)
                .environment(updater)
                // The better-titles switch (Extras) and the engine and key rows
                // (Advanced) drive the shared service, the same instance the
                // pipeline's composers consult.
                .environment(pipeline.aiTriage)
                // The video transcript section's Try Again button (Advanced)
                // drives the same dispatcher the enrichment seam feeds.
                .environment(pipeline.transcriptDispatch)
        }
        .windowResizability(.contentSize)
    }
}

/// The menu-bar icon view. Lives for the app's lifetime so its `.task` is a reliable
/// app-launch hook — that's where we kick off `pipeline.start()`.
private struct MenuBarLabel: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    let start: @MainActor () async -> Void
    let applyMessagesSetting: @MainActor () async -> Void

    @State private var didStart = false

    var body: some View {
        iconView
            .task {
                guard !didStart else { return }
                didStart = true
                await start()
                presentSetupIfNeeded()
                presentPermissionsIfNeeded(appState.permissionState)
            }
            .onChange(of: appState.permissionState) { _, newValue in
                presentPermissionsIfNeeded(newValue)
            }
            .onChange(of: appState.settings.settings.readMessages) {
                Task { await applyMessagesSetting() }
            }
    }

    // Brand mark for the normal "capturing" state; SF Symbols for permission /
    // automation / paused states because those communicate clearly across all apps.
    // MenuBarIcon.imageset uses template-rendering-intent so macOS handles the
    // light/dark menu-bar inversion automatically.
    @ViewBuilder
    private var iconView: some View {
        Group {
            if let systemSymbol = systemIconName {
                Image(systemName: systemSymbol)
            } else {
                Image("MenuBarIcon")
            }
        }
        .accessibilityLabel(accessibilityStatus)
    }

    /// Same priority as the menu's status line, so the icon never says "fine"
    /// while the menu says something is wrong (an error used to show only
    /// inside the menu).
    private var systemIconName: String? {
        // Before the first launch check finishes the state is .unknown; that
        // is not a problem to flag yet.
        if appState.permissionState == .unknown { return nil }
        let line = appState.statusLine
        return line.kind == .capturing ? nil : line.iconName
    }

    private var accessibilityStatus: String {
        "Rapture: " + appState.statusLine.primary
    }

    /// A new user, or one who is in the middle of setup (turning on Full Disk
    /// Access restarts the app). Runs once, after the launch check has settled
    /// whether Messages can be read.
    private func presentSetupIfNeeded() {
        // No window may open in the test host (a fresh one looks like a new user).
        guard !ProcessInfo.processInfo.isRunningXCTests else { return }
        guard let step = SetupFlow.stepAtLaunch(
            progress: appState.state.state.setup, permission: appState.permissionState
        ) else { return }
        appState.setupCameBackAfterRestart =
            step == .folder && appState.state.state.setup?.step == .fullDiskAccess && appState.permissionState == .ok
        SetupFlow.go(to: step, appState: appState)
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "setup")
    }

    private func presentPermissionsIfNeeded(_ state: AppState.PermissionState) {
        guard SetupFlow.opensPermissionWindow(
            permission: state,
            progress: appState.state.state.setup,
            hasReadMessagesBefore: appState.state.state.hasReadMessagesBefore
        ) else { return }
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "permissions")
    }
}
