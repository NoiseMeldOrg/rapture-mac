import Foundation

/// The steps of the first-run window, in order. Raw values are stored in
/// state.json; never rename one.
enum SetupStep: String, Codable, Sendable, CaseIterable {
    /// How it works, and how this person will send notes.
    case welcome
    /// Full Disk Access. Skipped for someone who uses only the iPhone app.
    case fullDiskAccess
    /// Where notes go.
    case folder
    /// Send yourself a note and see it arrive.
    case test
    /// Where the app lives, and opening at login.
    case done
}

/// How far setup got. Stored, because turning on Full Disk Access restarts
/// the app in the middle. `PersistedState.setup` is nil for everyone who was
/// already using the app when setup was added: they never see it on its own.
struct SetupProgress: Codable, Sendable, Equatable {
    enum Status: String, Codable, Sendable {
        /// The window should be on screen; a relaunch brings it back.
        case open
        /// Closed on the Full Disk Access step after opening System Settings.
        /// Comes back only if the permission is there after a relaunch.
        case waitingForRestart
        /// Closed early. The menu offers to continue; nothing opens by itself.
        case closed
        case finished
    }

    var step: SetupStep = .welcome
    var status: Status = .open
}
