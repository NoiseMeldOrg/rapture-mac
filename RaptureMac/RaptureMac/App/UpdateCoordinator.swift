import Foundation
import Observation

/// The rules for updates, with no Sparkle in them so each can be tested:
/// when a new version gets a window and when only a mark, and how the restart
/// waits for the work in hand. `UpdaterController` connects it to Sparkle.
@Observable
@MainActor
final class UpdateCoordinator {
    enum Phase: Equatable {
        case idle
        /// Install was chosen and everything is ready; notes are being finished.
        case finishingWork
        /// Nothing is in hand any more. The app is about to restart.
        case restarting
    }

    /// A version found within this time after the app was ready counts as
    /// found on start. A Mac that was offline at login may get there later;
    /// then it is a mark, not a window in the middle of something.
    nonisolated static let startWindow: TimeInterval = 120
    /// How long the restart may take once nothing is in hand. If the app is
    /// still here after that, it goes back to work: notes must not wait for an
    /// update that isn't coming.
    nonisolated static let restartPatience: TimeInterval = 120
    /// The wait for the work in hand has no limit of its own. After this long
    /// its window offers a way out, so a job that never ends can't keep the
    /// app from saving notes, or from being quit, for good.
    nonisolated static let quitOfferAfter: TimeInterval = 30

    /// The version that is ready, for the mark on the icon, the line in the
    /// menu and the one in Settings. Nil when there is none, when it was
    /// skipped, and while automatic checks are off.
    private(set) var readyVersion: String?
    private(set) var phase: Phase = .idle
    /// An update installs when the app quits, so a quit waits for work too.
    private(set) var installsOnQuit = false
    /// The wait takes long; the window has a Quit Now button.
    private(set) var offersQuit = false
    /// Goes up each time something has to wait, so that a closed window comes
    /// back when the person asks again.
    private(set) var waits = 0

    /// Brings the window with what's new and the choices to the front.
    @ObservationIgnored var showWindow: () -> Void = {}
    @ObservationIgnored var checksAutomatically: () -> Bool = { true }
    /// Setup, a permission step or a question is on screen.
    @ObservationIgnored var isBusyWithPerson: () -> Bool = { false }
    /// Saves what can go on after a restart, and takes it back up.
    @ObservationIgnored var prepareForRestart: () -> Void = {}
    @ObservationIgnored var carryOn: () -> Void = {}
    /// Tells the app to quit.
    @ObservationIgnored var quit: () -> Void = {}

    @ObservationIgnored private let work: WorkInHand
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async -> Void
    @ObservationIgnored private var windowIsDue = false
    @ObservationIgnored private var looksAgain = false
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var waitNumber = 0
    /// Lets the app go that was told to quit and is waiting.
    @ObservationIgnored private var heldQuit: (() -> Void)?
    @ObservationIgnored private var quitsRegardless = false

    init(work: WorkInHand, sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.work = work
        self.sleep = sleep
    }

    // MARK: - A new version

    /// A check that the person did not ask for found a version.
    func found(_ version: String, secondsAfterStart: TimeInterval?) {
        guard checksAutomatically() else { return }
        readyVersion = version
        guard let seconds = secondsAfterStart, seconds <= Self.startWindow else { return }
        windowIsDue = true
        showWindowIfDue()
    }

    /// Shows the window that is due, or looks again in a moment while setup, a
    /// permission step or a question is on screen.
    func showWindowIfDue() {
        guard windowIsDue else { return }
        guard isBusyWithPerson() else {
            windowIsDue = false
            return showWindow()
        }
        guard !looksAgain else { return }
        looksAgain = true
        Task {
            await sleep(2)
            looksAgain = false
            showWindowIfDue()
        }
    }

    func nothingNew() {
        readyVersion = nil
        windowIsDue = false
    }

    enum Choice { case install, later, skip }

    func chose(_ choice: Choice, version: String) {
        windowIsDue = false
        switch choice {
        case .skip: readyVersion = nil
        // Later keeps the mark, so it can be found again without a new window.
        case .later, .install: readyVersion = checksAutomatically() ? version : nil
        }
    }

    func automaticChecksChanged(on: Bool) {
        if !on { nothingNew() }
    }

    // MARK: - The restart

    /// Everything is downloaded and checked, and the app would restart now.
    /// Returns true when it must wait; `install` is then called once nothing
    /// is in hand. No new work starts from here on.
    func holdRestart(until install: @escaping () -> Void) -> Bool {
        attempt += 1
        let thisAttempt = attempt
        work.stopTakingWork()
        prepareForRestart()
        guard !work.isIdle else {
            restart(thisAttempt)
            return false
        }
        beginWait()
        Task {
            await work.whenIdle()
            guard thisAttempt == attempt, phase == .finishingWork else { return }
            restart(thisAttempt)
            install()
        }
        return true
    }

    private func beginWait() {
        waits += 1
        guard phase != .finishingWork else { return }
        phase = .finishingWork
        waitNumber += 1
        let thisWait = waitNumber
        Task {
            await sleep(Self.quitOfferAfter)
            guard thisWait == waitNumber, phase == .finishingWork else { return }
            offersQuit = true
        }
    }

    private func restart(_ thisAttempt: Int) {
        phase = .restarting
        offersQuit = false
        installsOnQuit = true
        Task {
            await sleep(Self.restartPatience)
            guard thisAttempt == attempt, phase == .restarting else { return }
            goBackToWork()
        }
    }

    /// The update failed, was cancelled, or never came.
    func goBackToWork() {
        // The person asked to quit; that still happens after the work in hand.
        guard !isHoldingQuit else { return }
        attempt += 1
        guard phase != .idle || !work.acceptsNewWork else { return }
        phase = .idle
        offersQuit = false
        work.takeWorkAgain()
        carryOn()
    }

    func willInstallOnQuit(_ version: String) {
        installsOnQuit = true
        if checksAutomatically() { readyVersion = version }
    }

    func updateWasDropped() { installsOnQuit = false }

    /// Asked when the app is told to quit. Returns true when the app has to
    /// stay for now: an update installs right after it, and a note is in hand.
    /// `ready` is called when it may go, and has to tell the app to quit again.
    /// Only the first Quit waits: someone who quits a second time means it.
    func holdQuit(until ready: @escaping () -> Void) -> Bool {
        guard installsOnQuit || phase != .idle, !work.isIdle, !quitsRegardless else { return false }
        guard heldQuit == nil else {
            quitsRegardless = true
            return false
        }
        heldQuit = ready
        attempt += 1
        work.stopTakingWork()
        prepareForRestart()
        beginWait()
        Task {
            await work.whenIdle()
            letGo()
        }
        return true
    }

    var isHoldingQuit: Bool { heldQuit != nil }

    /// "Quit Now", or Quit for the second time. What is not finished stays
    /// where it was and is started again when the app opens.
    func quitNow() {
        quitsRegardless = true
        if isHoldingQuit { letGo() } else { quit() }
    }

    private func letGo() {
        guard let ready = heldQuit else { return }
        heldQuit = nil
        quitsRegardless = true
        ready()
    }
}

/// What the app says about updates.
enum UpdateWords {
    nonisolated static let ready = "A new version of Rapture is ready."
    nonisolated static let finishing = "Rapture will update as soon as it finishes saving your notes."
    nonisolated static let restarting = "Rapture is updating and opens again in a moment."
    nonisolated static let arrivingNotes = "You can close this window. Notes that arrive now are saved after the update."
    nonisolated static let wayOut = "Taking long? You can quit. A note that isn't finished is started again when Rapture opens."
    /// Quitting in the middle of a move loses nothing, but leaves the notes in
    /// two places, so it says so.
    nonisolated static let wayOutOfAMove = "Your notes folder is still being moved. If you quit now, your notes may end up in both folders."

    @MainActor static func line(_ updates: UpdateCoordinator) -> String? {
        switch updates.phase {
        case .finishingWork: return finishing
        case .restarting: return restarting
        case .idle: return updates.readyVersion == nil ? nil : ready
        }
    }
}
