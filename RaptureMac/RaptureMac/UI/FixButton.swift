import AppKit
import SwiftUI

/// The button that does what a `Fix` names. The menu, Activity, Settings and
/// setup use this one, so a problem has the same way out everywhere.
struct FixButton: View {
    let fix: Fix

    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(fix.label, action: run)
    }

    private func run() {
        switch fix {
        case .continueSetup:
            SetupFlow.resume(appState: appState)
            open("setup")
        case .fullDiskAccess, .allowReplies:
            open("permissions")
        case .resume:
            appState.settings.update { $0.paused = false }
        case .chooseFolder:
            openSettings(.general)
        case .phoneSettings:
            openSettings(.phone)
        case .advancedSettings:
            openSettings(.advanced)
        case .openNotesFolder:
            if let folder = appState.settings.settings.outputFolder { NSWorkspace.shared.open(folder) }
        case .openMessages:
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.MobileSMS") {
                NSWorkspace.shared.open(app)
            }
        case .activity:
            open("activity")
        case .reopenApp:
            AppRelauncher.relaunch()
        case .iCloudSettings:
            NSWorkspace.shared.open(SystemSettingsPage.appleAccount)
        }
    }

    private func openSettings(_ tab: SettingsTab) {
        appState.settingsTab = tab
        open("settings")
    }

    private func open(_ id: String) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
    }
}

/// Opening a note: in its own app when there is one, else shown in Finder.
enum NoteOpener {
    @MainActor
    static func open(_ note: URL) {
        if NSWorkspace.shared.urlForApplication(toOpen: note) != nil {
            NSWorkspace.shared.open(note)
        } else {
            showInFinder(note)
        }
    }

    @MainActor
    static func showInFinder(_ note: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([note])
    }
}

/// The pages of System Settings that Rapture sends people to.
enum SystemSettingsPage {
    static let fullDiskAccess = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
    static let automation = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
    static let appleAccount = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings")!
    static let appleIntelligence = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!
    static let loginItems = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
}
