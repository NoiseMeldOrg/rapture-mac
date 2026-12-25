import Foundation

/// The rules of the first-run window: which step comes next, what a relaunch
/// does, and what closing means. The views only draw what this decides.
@MainActor
enum SetupFlow {

    // MARK: - Pure rules

    /// The steps this person sees.
    static func steps(readMessages: Bool) -> [SetupStep] {
        SetupStep.allCases.filter { $0 != .fullDiskAccess || readMessages }
    }

    static func next(after step: SetupStep, readMessages: Bool) -> SetupStep? {
        guard let index = SetupStep.allCases.firstIndex(of: step) else { return nil }
        let visible = steps(readMessages: readMessages)
        return SetupStep.allCases[(index + 1)...].first(where: visible.contains)
    }

    static func previous(before step: SetupStep, readMessages: Bool) -> SetupStep? {
        guard let index = SetupStep.allCases.firstIndex(of: step) else { return nil }
        let visible = steps(readMessages: readMessages)
        return SetupStep.allCases[..<index].last(where: visible.contains)
    }

    /// The step to open at launch, or nil to stay out of the way. Called once
    /// the launch check of the Messages permission has finished.
    static func stepAtLaunch(
        progress: SetupProgress?,
        permission: AppState.PermissionState
    ) -> SetupStep? {
        guard let progress else { return nil }
        let allowed = permission == .ok || permission == .notNeeded
        switch progress.status {
        case .open:
            return progress.step == .fullDiskAccess && allowed ? .folder : progress.step
        case .waitingForRestart:
            return allowed ? .folder : nil
        case .closed, .finished:
            return nil
        }
    }

    /// Whether the stand-alone Full Disk Access window may open by itself.
    /// Only for someone whose texts were saved before (the permission was
    /// lost) or who was here before setup existed. A new user meets the
    /// question inside setup, and one who skipped it is not asked again at
    /// every launch: the menu says what is missing.
    static func opensPermissionWindow(
        permission: AppState.PermissionState,
        progress: SetupProgress?,
        hasReadMessagesBefore: Bool
    ) -> Bool {
        guard permission == .fullDiskAccessRequired else { return false }
        guard let progress else { return true }
        return hasReadMessagesBefore && progress.status != .open
    }

    /// The first note that came from the iPhone after the test step opened.
    /// A text file sorted in the notes folder or a waiting note that moved
    /// over is saved too, but it says nothing about the phone.
    static func arrival(in events: [ActivityEvent], since start: Date) -> ActivityEvent? {
        events.last { event in
            event.at >= start && [.filed, .meetingFiled, .queued].contains(event.kind)
                && [.iMessage, .iPhoneApp].contains(event.source)
        }
    }

    // MARK: - Moving through it

    /// True while a new user is still inside setup, so the default folder is
    /// not made before they are asked (macOS would interrupt the welcome with
    /// a question about the Documents folder). A note that arrives first makes
    /// the folder at once: saving never waits for an answer.
    static func holdsDefaultFolder(appState: AppState) -> Bool {
        guard let progress = appState.state.state.setup else { return false }
        return (progress.status == .open || progress.status == .waitingForRestart)
            && appState.state.state.destinationChoicePending
    }

    static func go(to step: SetupStep, appState: AppState) {
        appState.state.update { $0.setup = SetupProgress(step: step, status: .open) }
    }

    /// The answer on the first step. "Only the iPhone app" turns the Messages
    /// part off, and with it every warning about Full Disk Access.
    static func setReadMessages(_ on: Bool, appState: AppState) {
        guard appState.settings.settings.readMessages != on else { return }
        appState.settings.update { $0.readMessages = on }
    }

    /// Settings → Run Setup Again. Changes nothing until the person does.
    static func runAgain(appState: AppState) {
        go(to: .welcome, appState: appState)
    }

    /// The menu's "Continue Setup…": back to where it stopped, or to the Full
    /// Disk Access step when that was skipped and is what is missing.
    static func resume(appState: AppState) {
        let step = appState.state.state.setup?.step ?? .welcome
        let missing = appState.permissionState == .fullDiskAccessRequired
        go(to: missing && step != .welcome ? .fullDiskAccess : step, appState: appState)
    }

    static func finish(appState: AppState) {
        appState.state.update {
            $0.setup = SetupProgress(step: .done, status: .finished)
            $0.destinationChoicePending = false
        }
        appState.settings.ensureDefaultOutputFolder()
    }

    /// The window was closed. `openedSystemSettings` is true when the person
    /// went to System Settings from the Full Disk Access step: they may be
    /// about to restart the app, so setup may come back once it has worked.
    static func close(appState: AppState, openedSystemSettings: Bool) {
        guard let progress = appState.state.state.setup, progress.status == .open else { return }
        let waiting = progress.step == .fullDiskAccess
            && openedSystemSettings
            && appState.permissionState == .fullDiskAccessRequired
        appState.state.update { $0.setup?.status = waiting ? .waitingForRestart : .closed }
        guard !waiting else { return }
        // The folder question stays open for the menu's quiet offer.
        DestinationChoiceFlow.dismiss(appState: appState)
        appState.settings.ensureDefaultOutputFolder()
    }
}
