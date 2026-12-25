import AppKit
import Foundation

/// Plain-language pre-prompt before the Reminders/Calendars TCC dialogs, and
/// the after-deny nudge with a System Settings deep link. Same shape as
/// `AutomationPrompt`; kind-parameterized because the two grants are separate
/// on macOS 14+. Cancel just aborts the toggle (unlike Automation's Quit —
/// handoff is optional, replies are core).
@MainActor
enum HandoffPrompt {
    enum PrePromptResult {
        case proceed
        case cancel
    }

    static func settingsURL(for kind: HandoffKind) -> URL {
        switch kind {
        case .reminder:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!
        case .event:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!
        }
    }

    @discardableResult
    static func showPrePrompt(kind: HandoffKind) -> PrePromptResult {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        switch kind {
        case .reminder:
            alert.messageText = "Let Rapture add reminders?"
            alert.informativeText = """
                When a note says “remind me to…”, Rapture also makes a reminder. The note is saved either way.

                Your Mac asks next. Click Allow Full Access.
                """
        case .event:
            alert.messageText = "Let Rapture add appointments?"
            alert.informativeText = """
                When a note has a day and a time for an appointment, Rapture also puts it in your calendar. The note is saved either way.

                Your Mac asks next. Click Allow Full Access.
                """
        }
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")

        let response = alert.runModal()
        return response == .alertFirstButtonReturn ? .proceed : .cancel
    }

    static func showDenied(kind: HandoffKind) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = kind == .reminder ? "Rapture isn't allowed to add reminders" : "Rapture isn't allowed to add appointments"
        let pane = kind == .reminder ? "Reminders" : "Calendars"
        alert.informativeText = """
            In System Settings, under Privacy & Security > \(pane), find Rapture and allow Full Access. Then turn this on again.
            """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            NSWorkspace.shared.open(settingsURL(for: kind))
        }
    }
}
