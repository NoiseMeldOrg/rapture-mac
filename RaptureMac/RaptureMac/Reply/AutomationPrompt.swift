import AppKit
import Foundation

@MainActor
enum AutomationPrompt {
    private static let automationSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!

    enum PrePromptResult {
        case proceed
        /// The user doesn't want replies: reply mode is switched to Never.
        case noReplies
        /// The question went away without a click, as when the app quits. That
        /// is not a yes: no text may go out.
        case notAnswered
    }

    @discardableResult
    static func showPrePrompt(settings: SettingsStore? = nil) -> PrePromptResult {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Should Rapture text you back?"
        alert.informativeText = """
            Rapture can answer each note with “✅ Saved”, so you know on your iPhone that it worked.

            Your Mac asks next. Click OK.
            """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Text Me Back")
        alert.addButton(withTitle: "No Replies")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            return .proceed
        case .alertSecondButtonReturn:
            settings?.update { $0.replyMode = .off }
            return .noReplies
        default:
            return .notAnswered
        }
    }

    static func showDenied() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Your Mac is blocking Rapture's replies"
        alert.informativeText = """
            Your notes are still being saved. Only the “✅ Saved” replies are blocked.

            In System Settings, under Privacy & Security > Automation, find Rapture and turn on Messages.
            """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            NSWorkspace.shared.open(automationSettingsURL)
        }
    }
}
