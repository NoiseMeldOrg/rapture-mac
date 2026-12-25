import Foundation

/// The one thing a person can do about a problem, as a button. `FixButton`
/// draws it and does it; this only names it.
enum Fix: Equatable, Sendable {
    case continueSetup
    case fullDiskAccess
    case allowReplies
    case resume
    case chooseFolder
    case openNotesFolder
    case openMessages
    case phoneSettings
    case advancedSettings
    case activity
    case reopenApp
    case iCloudSettings

    var label: String {
        switch self {
        case .continueSetup: return "Continue Setup…"
        case .fullDiskAccess, .allowReplies: return "Fix This…"
        case .resume: return "Resume"
        case .chooseFolder: return "Choose Another Folder…"
        case .openNotesFolder: return "Open Notes Folder"
        case .openMessages: return "Open Messages"
        case .phoneSettings, .advancedSettings: return "Open Settings…"
        case .activity: return "See What Happened…"
        case .reopenApp: return "Reopen Rapture"
        case .iCloudSettings: return "Open System Settings"
        }
    }
}

/// How an error is told: what happened, why and what comes next, and a button
/// when there is one. The menu and the Activity window show the same words.
/// The reason itself is the stored `ErrorRecord.message`.
struct ProblemWords: Equatable, Sendable {
    var title: String
    var detail: String
    var fix: Fix?

    /// How a message about a note Rapture stopped trying to save begins.
    /// Retry advice would be wrong after it.
    nonisolated static let stoppedTrying = "Rapture stopped trying"
    private nonisolated static let legacyStoppedTrying = "Gave up"

    nonisolated static func stoppedTrying(_ message: String) -> Bool {
        message.hasPrefix(stoppedTrying) || message.hasPrefix(legacyStoppedTrying)
    }

    nonisolated static let repliesBlocked = "Your Mac is blocking the “✅ Saved” replies."

    /// Also as 1.0.153 and older stored it.
    nonisolated static func repliesBlocked(_ message: String) -> Bool {
        message == repliesBlocked || message == "Automation permission needed for Messages"
    }

    init(title: String, detail: String, fix: Fix?) {
        self.title = title
        self.detail = detail
        self.fix = fix
    }

    init(_ error: ErrorRecord) {
        let reason = NoteWords.sentence(error.message)
        switch error.source {
        case .capture:
            title = "A note couldn't be saved."
            if Self.stoppedTrying(error.message) {
                detail = reason
                fix = .activity
            } else {
                detail = "\(reason) Rapture tries again every minute."
                fix = .chooseFolder
            }
        case .queue:
            title = "A waiting note couldn't be saved."
            detail = "\(reason) Rapture tries again every minute."
            fix = .chooseFolder
        case .relay:
            title = "There's a problem with a note from your iPhone."
            detail = reason
            fix = .activity
        case .triage:
            title = "A text file in your notes folder couldn't be sorted."
            detail = reason
            fix = .openNotesFolder
        case .attachments:
            title = "Your note is saved, but a photo or file is missing."
            detail = reason
            fix = .activity
        case .reply where Self.repliesBlocked(error.message):
            // The permission state is only known once a reply is tried; after
            // a restart this error is all there is.
            title = "Notes are being saved, but Rapture can't text you back."
            detail = reason
            fix = .allowReplies
        case .reply:
            title = "Your note is saved, but the reply didn't go out."
            detail = reason
            fix = .openMessages
        case .folder:
            title = "Your notes couldn't be moved."
            detail = reason
            fix = .chooseFolder
        case .messagesDatabase:
            title = "Rapture can't read your Messages right now."
            detail = "New texts to yourself are not being saved. Reopen Rapture. If that doesn't help, restart your Mac."
            fix = .reopenApp
        case .ai:
            title = "Your notes are saved, but without better titles."
            detail = reason
            fix = .advancedSettings
        }
    }

    /// True when notes are not being saved because of it. These come first.
    nonisolated static func stopsNotes(_ source: ErrorSource) -> Bool {
        switch source {
        case .capture, .queue, .relay, .triage, .messagesDatabase: return true
        case .attachments, .reply, .folder, .ai: return false
        }
    }

    /// The problem to show when there are several: one that stops notes before
    /// one that doesn't, and the newest first.
    nonisolated static func mostUrgent(_ errors: [ErrorRecord]) -> ErrorRecord? {
        let shown = errors.filter { !$0.message.isEmpty }
        return shown.filter { stopsNotes($0.source) }.max { $0.at < $1.at } ?? shown.max { $0.at < $1.at }
    }
}
