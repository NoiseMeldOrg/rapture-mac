import Foundation

/// The menu's answer to "is it working?": one sentence, what it means, and the
/// button that fixes it. The menu bar icon uses the same answer.
///
/// Priority (highest first): setup not finished > nothing switched on > Full
/// Disk Access > paused > notes drive missing > an error that stops notes >
/// replies blocked > any other error > working. Anything that stops notes from
/// being saved outranks anything that doesn't.
/// Pure so the order and the words can be unit-tested without a SwiftUI host.
enum MenuBarStatus {
    enum Kind: Equatable {
        case capturing
        case setupUnfinished
        case nothingOn
        case paused
        case fullDiskAccessNeeded
        case automationNeeded
        case destinationOffline
        case error
    }

    struct Line: Equatable {
        var kind: Kind
        /// Says whether notes are being saved.
        var primary: String
        /// Why, or what to do. Nil when the first line says it all.
        var detail: String?
        var fix: Fix?
        var iconName: String
    }

    static func line(
        permission: AppState.PermissionState,
        automation: AutomationPermissionState,
        paused: Bool,
        destinationOffline: Bool = false,
        queuedCount: Int = 0,
        errors: [ErrorRecord] = [],
        repliesOff: Bool = false,
        iPhoneAppOn: Bool = true,
        setup: SetupProgress? = nil,
        hasReadMessagesBefore: Bool = false,
        hasSavedNotes: Bool = true
    ) -> Line {
        let warning = "exclamationmark.triangle.fill"

        // Setup counts as unfinished only while something is missing. Someone
        // who runs it again on a working app is not told it isn't set up.
        if let setup, setup.status != .finished, permission == .fullDiskAccessRequired, !hasReadMessagesBefore {
            return Line(
                kind: .setupUnfinished, primary: "Rapture isn't set up yet.",
                detail: "Finish the last steps to start saving notes.",
                fix: .continueSetup, iconName: warning)
        }
        if permission == .notNeeded && !iPhoneAppOn {
            return Line(
                kind: .nothingOn, primary: "Rapture isn't saving any notes.",
                detail: "Texts to yourself and the iPhone app are both turned off.",
                fix: .phoneSettings, iconName: warning)
        }
        if permission == .fullDiskAccessRequired {
            return Line(
                kind: .fullDiskAccessNeeded, primary: "Rapture can't read your Messages.",
                detail: "Notes you text yourself are not being saved. Turn on Full Disk Access to fix it.",
                fix: .fullDiskAccess, iconName: warning)
        }
        if paused {
            return Line(
                kind: .paused, primary: "Paused.", detail: "New notes wait until you resume.",
                fix: .resume, iconName: "pause.fill")
        }
        if destinationOffline {
            return Line(
                kind: .destinationOffline, primary: "Your notes drive isn't connected.",
                detail: offlineDetail(queuedCount: queuedCount), fix: nil, iconName: warning)
        }
        let urgent = ProblemWords.mostUrgent(errors)
        if let urgent, ProblemWords.stopsNotes(urgent.source) {
            return problem(urgent, icon: warning)
        }
        // With replies off, a blocked Messages permission changes nothing.
        if automation == .required && !repliesOff {
            return Line(
                kind: .automationNeeded, primary: "Notes are being saved, but Rapture can't text you back.",
                detail: "Your Mac is blocking the “✅ Saved” replies.",
                fix: .allowReplies, iconName: warning)
        }
        if let urgent {
            return problem(urgent, icon: warning)
        }
        guard hasSavedNotes else {
            return Line(
                kind: .capturing, primary: "Ready for your first note.",
                detail: permission == .notNeeded
                    ? "Record one in the Rapture app on your iPhone."
                    : "Say to your iPhone: “Hey Siri, text me…”",
                fix: nil, iconName: "checkmark.circle.fill")
        }
        return Line(
            kind: .capturing, primary: "Working. Your notes are being saved.",
            detail: nil, fix: nil, iconName: "checkmark.circle.fill")
    }

    private static func problem(_ error: ErrorRecord, icon: String) -> Line {
        let words = ProblemWords(error)
        return Line(kind: .error, primary: words.title, detail: words.detail, fix: words.fix, iconName: icon)
    }

    /// What happens to notes while the drive is away.
    static func offlineDetail(queuedCount: Int) -> String {
        switch queuedCount {
        case ..<1:
            return "New notes stay safe on this Mac and move over when you connect it."
        case 1:
            return "1 new note is safe on this Mac and moves over when you connect it."
        default:
            return "\(queuedCount) new notes are safe on this Mac and move over when you connect it."
        }
    }

    /// Notes waiting behind an older one while the drive is there.
    static func waitingDetail(queuedCount: Int) -> String {
        queuedCount == 1
            ? "1 note is waiting for an earlier one to be saved first."
            : "\(queuedCount) notes are waiting for an earlier one to be saved first."
    }

    /// A note from the iPhone that iCloud has not delivered.
    static func stuckInICloud(minutes: Int) -> String {
        "A note from your iPhone has been stuck in iCloud for \(minutes) minutes. Open Rapture on your iPhone while it's on Wi-Fi."
    }
}

extension AppState {
    /// The status from everything the app knows right now. The menu and the
    /// menu bar icon both read this, so they can't disagree.
    var statusLine: MenuBarStatus.Line {
        MenuBarStatus.line(
            permission: permissionState,
            automation: automationPermissionState,
            paused: settings.settings.paused,
            destinationOffline: destinationOffline,
            queuedCount: queuedCaptureCount,
            errors: errors,
            repliesOff: settings.settings.replyMode == .off,
            iPhoneAppOn: settings.settings.relayEnabled,
            setup: state.state.setup,
            hasReadMessagesBefore: state.state.hasReadMessagesBefore,
            hasSavedNotes: state.state.lastCaptureAt != nil || activity.lastNote != nil
        )
    }
}
