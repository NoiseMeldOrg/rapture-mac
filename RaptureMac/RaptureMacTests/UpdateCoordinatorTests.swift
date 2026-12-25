import Sparkle
import XCTest
@testable import Rapture

/// The rules for updates: a window on start and only a mark later, nothing on
/// top of setup, nothing with the switch off, and a restart that waits for the
/// work in hand and for nothing else.
@MainActor
final class UpdateCoordinatorTests: XCTestCase {

    private var work: WorkInHand!
    private var updates: UpdateCoordinator!
    private var windows = 0
    private var automatic = true
    private var busyWithPerson = false
    private var saved = 0
    private var carriedOn = 0

    override func setUp() async throws {
        work = WorkInHand()
        // Every pause ends at once, except the long one that guards a restart.
        updates = UpdateCoordinator(work: work, sleep: { seconds in
            if seconds >= UpdateCoordinator.restartPatience { try? await Task.sleep(for: .seconds(3_600)) } else { await Task.yield() }
        })
        windows = 0; automatic = true; busyWithPerson = false; saved = 0; carriedOn = 0
        updates.showWindow = { [unowned self] in windows += 1 }
        updates.checksAutomatically = { [unowned self] in automatic }
        updates.isBusyWithPerson = { [unowned self] in busyWithPerson }
        updates.prepareForRestart = { [unowned self] in saved += 1 }
        updates.carryOn = { [unowned self] in carriedOn += 1 }
    }

    private func settle() async { for _ in 0..<40 { await Task.yield() } }

    // MARK: - Window or mark

    func testFoundOnStartOpensTheWindowAndMarksTheIcon() {
        updates.found("1.0.200", secondsAfterStart: 5)
        XCTAssertEqual(windows, 1)
        XCTAssertEqual(updates.readyVersion, "1.0.200")
        XCTAssertEqual(UpdateWords.line(updates), "A new version of Rapture is ready.")
    }

    func testFoundLaterIsOnlyAMark() {
        updates.found("1.0.200", secondsAfterStart: nil)
        XCTAssertEqual(windows, 0)
        XCTAssertEqual(updates.readyVersion, "1.0.200")
    }

    func testAMacThatCameOnlineLateGetsAMark() {
        updates.found("1.0.200", secondsAfterStart: UpdateCoordinator.startWindow + 1)
        XCTAssertEqual(windows, 0)
        XCTAssertNotNil(updates.readyVersion)
    }

    func testTheWindowWaitsForSetupAPermissionStepOrAQuestion() async {
        busyWithPerson = true
        updates.found("1.0.200", secondsAfterStart: 5)
        await settle()
        XCTAssertEqual(windows, 0, "never on top of it")
        busyWithPerson = false
        await settle()
        XCTAssertEqual(windows, 1, "and once it is over, by itself")
        updates.showWindowIfDue()
        XCTAssertEqual(windows, 1, "one window, once")
    }

    func testLaterKeepsTheMarkAndSkipTakesItAway() {
        updates.found("1.0.200", secondsAfterStart: 5)
        updates.chose(.later, version: "1.0.200")
        XCTAssertEqual(updates.readyVersion, "1.0.200")
        updates.chose(.skip, version: "1.0.200")
        XCTAssertNil(updates.readyVersion)
        XCTAssertNil(UpdateWords.line(updates))
    }

    func testAVersionThatIsGoneTakesTheMarkWithIt() {
        updates.found("1.0.200", secondsAfterStart: nil)
        updates.nothingNew()
        XCTAssertNil(updates.readyVersion)
    }

    // MARK: - The switch

    func testWithTheSwitchOffThereIsNoWindowAndNoMark() {
        automatic = false
        updates.found("1.0.200", secondsAfterStart: 5)
        XCTAssertEqual(windows, 0)
        XCTAssertNil(updates.readyVersion)
        // Check Now still shows Sparkle's own window; Later leaves no mark.
        updates.chose(.later, version: "1.0.200")
        XCTAssertNil(updates.readyVersion)
    }

    func testSwitchingOffRemovesTheMarkAndTheWindowThatWasDue() async {
        busyWithPerson = true
        updates.found("1.0.200", secondsAfterStart: 5)
        automatic = false
        updates.automaticChecksChanged(on: false)
        busyWithPerson = false
        await settle()
        XCTAssertEqual(windows, 0)
        XCTAssertNil(updates.readyVersion)
    }

    // MARK: - The restart

    func testWithNothingInHandItRestartsAtOnce() {
        var installed = 0
        XCTAssertFalse(updates.holdRestart { installed += 1 }, "Sparkle goes on by itself")
        XCTAssertEqual(installed, 0)
        XCTAssertEqual(updates.phase, .restarting)
        XCTAssertFalse(work.acceptsNewWork, "nothing starts in the last moment")
    }

    func testBusyThenIdle() async {
        work.begin(.notes)
        work.begin(.transcript)
        var installed = 0
        XCTAssertTrue(updates.holdRestart { installed += 1 })
        XCTAssertEqual(updates.phase, .finishingWork)
        XCTAssertEqual(UpdateWords.line(updates), "Rapture will update as soon as it finishes saving your notes.")
        XCTAssertFalse(work.acceptsNewWork)
        XCTAssertEqual(saved, 1, "what can go on later is on disk")

        work.end(.notes)
        await settle()
        XCTAssertEqual(installed, 0, "the transcript is still running")
        work.end(.transcript)
        await settle()
        XCTAssertEqual(installed, 1)
        XCTAssertEqual(updates.phase, .restarting)
        await settle()
        XCTAssertEqual(installed, 1, "once")
    }

    func testAFolderMoveStartedDuringTheWaitIsFinishedToo() async {
        work.begin(.notes)
        var installed = 0
        _ = updates.holdRestart { installed += 1 }
        work.end(.notes)
        work.begin(.folderMove) // in the same moment, before the waiter wakes
        await settle()
        XCTAssertEqual(installed, 0)
        work.end(.folderMove)
        await settle()
        XCTAssertEqual(installed, 1)
    }

    func testAnUpdateThatFailsPutsEverythingBackToWork() async {
        work.begin(.notes)
        var installed = 0
        _ = updates.holdRestart { installed += 1 }
        updates.goBackToWork()
        XCTAssertTrue(work.acceptsNewWork)
        XCTAssertEqual(updates.phase, .idle)
        XCTAssertEqual(carriedOn, 1)
        work.end(.notes)
        await settle()
        XCTAssertEqual(installed, 0, "the old wait is over")
        updates.goBackToWork()
        XCTAssertEqual(carriedOn, 1, "said twice, done once")
    }

    func testARestartThatNeverComesDoesNotStopTheNotes() async {
        updates = UpdateCoordinator(work: work, sleep: { _ in await Task.yield() })
        updates.carryOn = { [unowned self] in carriedOn += 1 }
        _ = updates.holdRestart {}
        XCTAssertFalse(work.acceptsNewWork)
        await settle()
        XCTAssertTrue(work.acceptsNewWork, "after its patience runs out")
        XCTAssertEqual(carriedOn, 1)
        XCTAssertTrue(updates.installsOnQuit, "the installer may still be waiting for a quit")
    }

    // MARK: - Quitting

    func testAnOrdinaryQuitIsNeverHeld() {
        work.begin(.notes)
        XCTAssertFalse(updates.holdQuit {})
    }

    func testAQuitThatInstallsAnUpdateWaitsForTheNoteInHand() async {
        updates.willInstallOnQuit("1.0.200")
        XCTAssertFalse(updates.holdQuit {}, "nothing in hand")
        work.begin(.notes)
        var mayGo = 0
        XCTAssertTrue(updates.holdQuit { mayGo += 1 })
        await settle()
        XCTAssertEqual(mayGo, 0)
        work.end(.notes)
        await settle()
        XCTAssertEqual(mayGo, 1)
    }

    func testAQuitDuringTheWaitDoesNotAlsoRestart() async {
        work.begin(.notes)
        var installed = 0, mayGo = 0
        _ = updates.holdRestart { installed += 1 }
        XCTAssertTrue(updates.holdQuit { mayGo += 1 })
        work.end(.notes)
        await settle()
        XCTAssertEqual([installed, mayGo], [0, 1])
    }

    // MARK: - The way out

    func testASecondQuitGoesAtOnce() {
        updates.willInstallOnQuit("1.0.200")
        work.begin(.transcript) // and it never ends
        XCTAssertTrue(updates.holdQuit {})
        XCTAssertFalse(updates.holdQuit {}, "the second Quit goes through")
    }

    func testTheWindowOffersAWayOutAfterThirtySeconds() async {
        var asked: [TimeInterval] = [], pass: CheckedContinuation<Void, Never>?
        updates = UpdateCoordinator(work: work, sleep: { @MainActor seconds in
            asked.append(seconds)
            await withCheckedContinuation { pass = $0 }
        })
        work.begin(.transcript)
        _ = updates.holdRestart {}
        await settle()
        XCTAssertEqual(asked, [30])
        XCTAssertFalse(updates.offersQuit, "most waits are over long before")
        pass?.resume()
        await settle()
        XCTAssertTrue(updates.offersQuit)
    }

    func testAWaitThatIsOverOffersNothing() async {
        work.begin(.notes)
        _ = updates.holdRestart {}
        await settle()
        XCTAssertTrue(updates.offersQuit)
        work.end(.notes)
        await settle()
        XCTAssertFalse(updates.offersQuit, "it restarts now")
    }

    func testQuitNowWhileAnInstallWaits() {
        var quits = 0
        updates.quit = { [unowned self] in
            quits += 1
            XCTAssertFalse(updates.holdQuit {}, "this quit is not held")
        }
        work.begin(.transcript)
        _ = updates.holdRestart {}
        updates.quitNow()
        XCTAssertEqual(quits, 1)
    }

    func testQuitNowWhileAQuitWaitsLetsThatOneGoOnce() async {
        updates.willInstallOnQuit("1.0.200")
        work.begin(.notes)
        var mayGo = 0, quits = 0
        updates.quit = { quits += 1 }
        XCTAssertTrue(updates.holdQuit { mayGo += 1 })
        updates.quitNow()
        XCTAssertEqual([mayGo, quits], [1, 0])
        work.end(.notes)
        await settle()
        XCTAssertEqual(mayGo, 1, "macOS is answered once")
    }

    /// The real answer the app gives macOS. After `.terminateLater` macOS never
    /// asks again, and the second Quit would be lost.
    func testMacOSIsNotToldToWaitForAnAnswer() {
        let before = AppDelegate.updates
        defer { AppDelegate.updates = before }
        AppDelegate.updates = updates
        XCTAssertEqual(AppDelegate().applicationShouldTerminate(NSApp), .terminateNow)
        updates.willInstallOnQuit("1.0.200")
        work.begin(.transcript)
        XCTAssertEqual(AppDelegate().applicationShouldTerminate(NSApp), .terminateCancel, "it stays, and quits by itself later")
        XCTAssertEqual(AppDelegate().applicationShouldTerminate(NSApp), .terminateNow, "the second Quit")
    }

    func testAnUpdateThatIsDroppedDoesNotForgetThatThePersonQuit() async {
        updates.willInstallOnQuit("1.0.200")
        work.begin(.notes)
        var mayGo = 0
        _ = updates.holdQuit { mayGo += 1 }
        updates.updateWasDropped()
        updates.goBackToWork()
        XCTAssertFalse(work.acceptsNewWork, "nothing new is started any more")
        work.end(.notes)
        await settle()
        XCTAssertEqual(mayGo, 1)
    }

    func testAskingAgainBringsTheWindowBack() {
        work.begin(.notes)
        _ = updates.holdRestart {}
        XCTAssertEqual(updates.waits, 1)
        _ = updates.holdQuit {}
        XCTAssertEqual(updates.waits, 2)
    }

    // MARK: - Reopen Rapture

    func testItOpensOnlyAfterTheOldOneIsGone() async throws {
        let opened = FileManager.default.temporaryDirectory.appendingPathComponent("opened-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: opened) }
        // An app that takes its time to quit.
        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/bin/sleep")
        old.arguments = ["2.5"]
        try old.run()
        AppRelauncher.reopen(opened.path, after: old.processIdentifier, with: "/usr/bin/touch")
        try await Task.sleep(for: .seconds(1.8))
        XCTAssertTrue(old.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: opened.path), "one second was too early")
        for _ in 0..<60 where !FileManager.default.fileExists(atPath: opened.path) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(old.isRunning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: opened.path))
    }

    func testWithAnUpdateOnItsWayTheUpdateOpensTheApp() {
        let updater = UpdaterController(updates: updates)
        XCTAssertFalse(updater.restartsForAnUpdate(), "no update, so the button does it")
        work.begin(.notes)
        _ = updates.holdRestart {}
        XCTAssertTrue(updater.restartsForAnUpdate())
    }

    // MARK: - Under tests

    func testTheUpdaterIsInertHere() {
        let updater = UpdaterController(updates: updates)
        updater.startWhenReady()
        updater.showUpdate()
        updater.automaticallyChecksForUpdates = true
        XCTAssertFalse(updater.automaticallyChecksForUpdates)
        XCTAssertFalse(updater.canCheckForUpdates)
        XCTAssertNil(updater.lastUpdateCheckDate)
    }

    /// Sparkle's alerts wait for a click. A note must be saved meanwhile.
    /// Not `async`: only then does the main queue run from the run loop here, as
    /// it does in the app.
    func testNotesGoOnWhileAnUpdateAlertIsOpen() {
        for kind in ["error", "up to date"] {
            let alert = OpenAlert(hostBundle: .main, delegate: nil)
            let driver = OneClickUserDriver(windows: alert)
            let closed = expectation(description: kind)
            // From inside the main queue, as Sparkle does it.
            DispatchQueue.main.async {
                let problem = NSError(domain: "test", code: 1)
                if kind == "error" {
                    driver.showUpdaterError(problem) { closed.fulfill() }
                } else {
                    driver.showUpdateNotFoundWithError(problem) { closed.fulfill() }
                }
            }
            wait(for: [closed], timeout: 10)
            XCTAssertTrue(alert.aNoteWasSavedMeanwhile, kind)
        }
    }

    func testWords() {
        for text in [UpdateWords.ready, UpdateWords.finishing, UpdateWords.restarting] { PlainWords.check(text) }
    }
}

/// Stands in for Sparkle's alerts: waits like `runModal`, for a click that
/// never comes, and looks whether other work on the main queue goes on.
private final class OpenAlert: SPUStandardUserDriver {
    private(set) var aNoteWasSavedMeanwhile = false
    private var saved = false

    private func waitForAClick() {
        DispatchQueue.main.async { self.saved = true }
        let end = Date().addingTimeInterval(2)
        while !saved, Date() < end {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        // Read here: a moment later the queue goes on in any case.
        aNoteWasSavedMeanwhile = saved
    }

    override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        waitForAClick()
        acknowledgement()
    }

    override func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        waitForAClick()
        acknowledgement()
    }
}
