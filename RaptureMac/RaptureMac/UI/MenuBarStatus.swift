import Foundation

/// The menu's answer to "is it working?": one sentence, what it means, and the
/// button that fixes it. The menu bar icon uses the same answer.
///
/// Priority (highest first): setup not finished > nothing switched on > Full
/// Disk Access > the first check still running > paused > a note that couldn't
/// be saved > notes drive missing > any other error that stops notes > notes
/// from the iPhone app not arriving > replies blocked > any other error > an
/// update about to restart the app > working. Anything that stops notes from being saved outranks anything that
/// doesn't, and "Working" is said only when nothing is known to be stuck.
/// Pure so the order and the words can be unit-tested without a SwiftUI host.
enum MenuBarStatus {
    /// Notes from the iPhone app, as far as this Mac can tell.
    enum IPhoneNotes: Equatable {
        case fine
        /// iCloud has had a note for this many minutes without delivering it.
        case stuck(minutes: Int)
        /// They arrived before, and now their iCloud folder is gone, as after
        /// signing out of iCloud.
        case cannotArrive
    }

    enum Kind: Equatable {
        case starting
        case capturing
        case setupUnfinished
        case nothingOn
        case paused
        case fullDiskAccessNeeded
        case automationNeeded
        case destinationOffline
        case iPhoneNotesStuck
        case error
        /// No new note is taken until the app has restarted.
        case aboutToUpdate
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
        iPhoneNotes: IPhoneNotes = .fine,
        takesNewNotes: Bool = true,
        setup: SetupProgress? = nil,
        hasReadMessagesBefore: Bool = false,
        hasSavedNotes: Bool = true
    ) -> Line {
        let warning = "exclamationmark.triangle.fill"

        // Setup counts as unfinished only while something is missing. Someone
        // who runs it again on a working app is not told it isn't set up.
        let unfinished = setup.map { $0.status != .finished } == true && !hasReadMessagesBefore
        if unfinished, permission == .fullDiskAccessRequired, !hasSavedNotes {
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
                fix: unfinished ? .continueSetup : .fullDiskAccess, iconName: warning)
        }
        // Milliseconds at launch. Nothing is known yet, so nothing is claimed.
        if permission == .unknown {
            return Line(kind: .starting, primary: "Starting…", detail: nil, fix: nil, iconName: "ellipsis.circle")
        }
        if paused {
            return Line(
                kind: .paused, primary: "Paused.", detail: "New notes wait until you resume.",
                fix: .resume, iconName: "pause.fill")
        }
        // Above the missing drive: "new notes are safe on this Mac" is not true
        // while this Mac can't keep one either.
        if let failed = errors.first(where: { $0.source == .capture && !$0.message.isEmpty }) {
            return problem(failed, icon: warning)
        }
        if destinationOffline {
            return Line(
                kind: .destinationOffline, primary: "Your notes drive isn't connected.",
                detail: offlineDetail(queuedCount: queuedCount), fix: nil, iconName: warning)
        }
        // Without the Messages part there are no replies to go wrong.
        let urgent = ProblemWords.mostUrgent(permission == .notNeeded ? errors.filter { $0.source != .reply } : errors)
        if let urgent, ProblemWords.stopsNotes(urgent.source) {
            return problem(urgent, icon: warning)
        }
        switch iPhoneNotes {
        case .fine:
            break
        case .stuck(let minutes):
            return Line(
                kind: .iPhoneNotesStuck, primary: "A note from your iPhone hasn't arrived.",
                detail: stuckInICloud(minutes: minutes), fix: nil, iconName: warning)
        case .cannotArrive:
            return Line(
                kind: .iPhoneNotesStuck, primary: "Notes from your iPhone can't reach this Mac.",
                detail: turnOnICloudDrive, fix: .iCloudSettings, iconName: warning)
        }
        // With replies off, or without the Messages part, a blocked Messages
        // permission changes nothing.
        if automation == .required && !repliesOff && permission != .notNeeded {
            return Line(
                kind: .automationNeeded, primary: "Notes are being saved, but Rapture can't text you back.",
                detail: ProblemWords.repliesBlocked,
                fix: .allowReplies, iconName: warning)
        }
        if let urgent {
            return problem(urgent, icon: warning)
        }
        guard takesNewNotes else {
            return Line(
                kind: .aboutToUpdate, primary: "Rapture is about to update.",
                detail: "New notes wait and are saved right after.", fix: nil, iconName: "clock")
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
        "It has been stuck in iCloud for \(minutes) minutes. Open Rapture on your iPhone while it's on Wi-Fi."
    }

    static let turnOnICloudDrive = "On this Mac, open System Settings, click your name, then iCloud, and turn on iCloud Drive."

    /// A note from the iPhone waiting this long for iCloud is stuck.
    static let stuckAfter: TimeInterval = 10 * 60
    /// Someone who also texts themselves may have stopped using the iPhone
    /// app, so its missing folder is a problem only while they still used it.
    static let recentlyUsed: TimeInterval = 30 * 24 * 60 * 60

    static func iPhoneNotes(
        relay: RelayStatus, waitingSince: Date?, lastSaved: Date?, usesMessagesToo: Bool, now: Date = Date()
    ) -> IPhoneNotes {
        switch relay {
        case .off, .watching:
            return .fine
        case .waitingForDownload:
            guard let waitingSince, now.timeIntervalSince(waitingSince) >= stuckAfter else { return .fine }
            return .stuck(minutes: Int(now.timeIntervalSince(waitingSince) / 60))
        case .waitingForFolder:
            guard let lastSaved else { return .fine }
            return usesMessagesToo && now.timeIntervalSince(lastSaved) > recentlyUsed ? .fine : .cannotArrive
        }
    }
}

extension AppState {
    /// The same answer for the menu and Settings → Phone.
    var iPhoneNotes: MenuBarStatus.IPhoneNotes {
        MenuBarStatus.iPhoneNotes(
            relay: relayStatus, waitingSince: relayWaitingSince,
            lastSaved: state.state.relayFiledRecords.map(\.filedAt).max(),
            usesMessagesToo: settings.settings.readMessages)
    }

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
            iPhoneNotes: iPhoneNotes,
            takesNewNotes: work.acceptsNewWork,
            setup: state.state.setup,
            hasReadMessagesBefore: state.state.hasReadMessagesBefore,
            hasSavedNotes: state.state.lastCaptureAt != nil || activity.lastNote != nil
        )
    }
}
