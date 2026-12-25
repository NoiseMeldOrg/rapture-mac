import XCTest
@testable import Rapture

/// The menu's answer to "is it working?": which problem wins, and that every
/// answer says something a person can act on.
@MainActor
final class MenuBarStatusTests: XCTestCase {

    private func error(_ source: ErrorSource, _ message: String = "The disk is full", at seconds: TimeInterval = 0) -> ErrorRecord {
        ErrorRecord(source: source, message: message, at: Date(timeIntervalSince1970: 1_800_000_000 + seconds))
    }

    func testWorkingByDefault() {
        let line = MenuBarStatus.line(permission: .ok, automation: .ok, paused: false)
        XCTAssertEqual(line.kind, .capturing)
        XCTAssertEqual(line.primary, "Working. Your notes are being saved.")
        XCTAssertNil(line.fix)
    }

    func testANewUserIsToldWhatToDoFirst() {
        let texts = MenuBarStatus.line(permission: .ok, automation: .ok, paused: false, hasSavedNotes: false)
        XCTAssertEqual(texts.kind, .capturing)
        XCTAssertEqual(texts.primary, "Ready for your first note.")
        XCTAssertTrue(texts.detail?.contains("Hey Siri") == true)

        let iPhoneOnly = MenuBarStatus.line(permission: .notNeeded, automation: .ok, paused: false, hasSavedNotes: false)
        XCTAssertTrue(iPhoneOnly.detail?.contains("Rapture app") == true, "no word about texting for someone who doesn't")
    }

    func testFullDiskAccessBeatsEverythingElse() {
        let line = MenuBarStatus.line(
            permission: .fullDiskAccessRequired, automation: .required, paused: true,
            destinationOffline: true, queuedCount: 1, errors: [error(.capture)])
        XCTAssertEqual(line.kind, .fullDiskAccessNeeded)
        XCTAssertEqual(line.fix, .fullDiskAccess)
    }

    func testSomeoneWithoutTheMessagesPartIsNeverWarnedAboutIt() {
        let line = MenuBarStatus.line(permission: .notNeeded, automation: .ok, paused: false)
        XCTAssertEqual(line.kind, .capturing)
    }

    func testNothingSwitchedOnIsSaidPlainly() {
        let line = MenuBarStatus.line(permission: .notNeeded, automation: .ok, paused: false, iPhoneAppOn: false)
        XCTAssertEqual(line.kind, .nothingOn)
        XCTAssertEqual(line.fix, .phoneSettings)
    }

    // MARK: - What stops notes comes before what doesn't

    func testPausedBeatsBlockedRepliesAndErrors() {
        let line = MenuBarStatus.line(permission: .ok, automation: .required, paused: true, errors: [error(.capture)])
        XCTAssertEqual(line.kind, .paused)
        XCTAssertEqual(line.iconName, "pause.fill")
        XCTAssertEqual(line.fix, .resume)
    }

    func testPausedBeatsAMissingDrive() {
        let line = MenuBarStatus.line(permission: .ok, automation: .ok, paused: true, destinationOffline: true, queuedCount: 3)
        XCTAssertEqual(line.kind, .paused)
    }

    func testAMissingDriveBeatsAnOlderErrorFromElsewhere() {
        let line = MenuBarStatus.line(
            permission: .ok, automation: .ok, paused: false, destinationOffline: true, queuedCount: 3, errors: [error(.relay)])
        XCTAssertEqual(line.kind, .destinationOffline)
        XCTAssertEqual(line.primary, "Your notes drive isn't connected.")
        XCTAssertEqual(line.detail, "3 new notes are safe on this Mac and move over when you connect it.")
    }

    func testANoteThisMacCannotKeepBeatsTheMissingDrive() {
        let line = MenuBarStatus.line(
            permission: .ok, automation: .ok, paused: false, destinationOffline: true, queuedCount: 3, errors: [error(.capture)])
        XCTAssertEqual(line.primary, "A note couldn't be saved.", "“new notes are safe on this Mac” would be false")
    }

    func testAMissingDriveWithNothingWaitingNamesNoNumber() {
        let line = MenuBarStatus.line(permission: .ok, automation: .ok, paused: false, destinationOffline: true)
        XCTAssertEqual(line.detail, "New notes stay safe on this Mac and move over when you connect it.")
    }

    func testASaveErrorIsNotHiddenByBlockedReplies() {
        let line = MenuBarStatus.line(permission: .ok, automation: .required, paused: false, errors: [error(.capture)])
        XCTAssertEqual(line.kind, .error)
        XCTAssertEqual(line.primary, "A note couldn't be saved.")
    }

    func testBlockedRepliesSayThatNotesAreSaved() {
        let line = MenuBarStatus.line(permission: .ok, automation: .required, paused: false, errors: [error(.reply)])
        XCTAssertEqual(line.kind, .automationNeeded)
        XCTAssertTrue(line.primary.contains("Notes are being saved"))
        XCTAssertEqual(line.fix, .allowReplies)
    }

    func testSomeoneWithoutTheMessagesPartHearsNothingAboutReplies() {
        let line = MenuBarStatus.line(
            permission: .notNeeded, automation: .required, paused: false,
            errors: [error(.reply, ProblemWords.repliesBlocked)])
        XCTAssertEqual(line.kind, .capturing)
    }

    func testAnOlderErrorThatStopsNotesBeatsANewerOneThatDoesNot() {
        let line = MenuBarStatus.line(
            permission: .ok, automation: .ok, paused: false,
            errors: [error(.capture, at: 0), error(.ai, "Claude didn't accept your key", at: 60)])
        XCTAssertEqual(line.primary, "A note couldn't be saved.")
    }

    func testEmptyErrorIsTreatedAsNoError() {
        let line = MenuBarStatus.line(permission: .ok, automation: .ok, paused: false, errors: [error(.capture, "")])
        XCTAssertEqual(line.kind, .capturing)
    }

    func testNothingIsClaimedBeforeTheFirstCheck() {
        let line = MenuBarStatus.line(permission: .unknown, automation: .ok, paused: false)
        XCTAssertEqual(line.kind, .starting)
        XCTAssertEqual(line.primary, "Starting…")
    }

    func testNotesThatCannotArriveComeBeforeBlockedReplies() {
        for (notes, words) in [
            (MenuBarStatus.IPhoneNotes.stuck(minutes: 15), "A note from your iPhone hasn't arrived."),
            (.cannotArrive, "Notes from your iPhone can't reach this Mac."),
        ] {
            let line = MenuBarStatus.line(permission: .ok, automation: .required, paused: false, iPhoneNotes: notes)
            XCTAssertEqual(line.kind, .iPhoneNotesStuck)
            XCTAssertEqual(line.primary, words)
        }
    }

    // MARK: - Setup

    func testUnfinishedSetupOffersToContinueOnlyWhileSomethingIsMissing() {
        func line(_ permission: AppState.PermissionState, _ status: SetupProgress.Status, before: Bool = false) -> MenuBarStatus.Line {
            MenuBarStatus.line(
                permission: permission, automation: .ok, paused: false,
                setup: SetupProgress(step: .welcome, status: status), hasReadMessagesBefore: before, hasSavedNotes: before)
        }
        for status in [SetupProgress.Status.open, .waitingForRestart, .closed] {
            XCTAssertEqual(line(.fullDiskAccessRequired, status).kind, .setupUnfinished)
            XCTAssertEqual(line(.fullDiskAccessRequired, status).fix, .continueSetup)
        }
        XCTAssertEqual(line(.fullDiskAccessRequired, .finished).kind, .fullDiskAccessNeeded, "skipped in setup: say what is missing")
        XCTAssertEqual(line(.ok, .open).kind, .capturing, "running setup again on a working app is not a problem")
        XCTAssertEqual(line(.fullDiskAccessRequired, .closed, before: true).kind, .fullDiskAccessNeeded,
                       "it was set up; the permission was lost")
    }

    // MARK: - Every state

    func testEveryProblemSaysMoreThanItsNameAndHasNoDeveloperWords() {
        var lines = ErrorSource.allCases.map {
            MenuBarStatus.line(permission: .ok, automation: .ok, paused: false, errors: [error($0)])
        }
        lines += [
            MenuBarStatus.line(permission: .fullDiskAccessRequired, automation: .ok, paused: false),
            MenuBarStatus.line(permission: .fullDiskAccessRequired, automation: .ok, paused: false, setup: SetupProgress(), hasSavedNotes: false),
            MenuBarStatus.line(permission: .ok, automation: .required, paused: false),
            MenuBarStatus.line(permission: .ok, automation: .ok, paused: true),
            MenuBarStatus.line(permission: .ok, automation: .ok, paused: false, destinationOffline: true, queuedCount: 1),
            MenuBarStatus.line(permission: .notNeeded, automation: .ok, paused: false, iPhoneAppOn: false),
            MenuBarStatus.line(permission: .ok, automation: .ok, paused: false, iPhoneNotes: .stuck(minutes: 15)),
            MenuBarStatus.line(permission: .ok, automation: .ok, paused: false, iPhoneNotes: .cannotArrive),
        ]
        for line in lines {
            XCTAssertNotEqual(line.kind, .capturing)
            XCTAssertTrue(line.primary.hasSuffix("."), line.primary)
            XCTAssertFalse((line.detail ?? "").isEmpty, "\(line.primary) needs a reason or a next step")
            PlainWords.check(line.primary)
            PlainWords.check(line.detail ?? "")
            // Nothing on this Mac to click for these: the way out is a drive or the iPhone.
            if line.kind != .destinationOffline, line.primary != "A note from your iPhone hasn't arrived." {
                XCTAssertNotNil(line.fix, "\(line.primary) needs a way out")
            }
        }
    }
}

/// Words the app must not show a person outside Settings → Advanced.
enum PlainWords {
    static let banned = [
        "capture", "triage", "allowlist", "relay", "destination", "enrich", "handoff", "spool", "queue",
        "deterministic", "markdown", "git", "repo", "scaffold", "raw", "daemon", "frontmatter", "output folder", "—", "–",
    ]

    static func check(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let words = text.lowercased()
        for word in banned {
            // Whole word (or its plural or verb ending), so "drawn" is not "raw".
            let pattern = word.first?.isLetter == true ? "\\b\(word)(s|d|ed|r|ing)?\\b" : word
            XCTAssertNil(words.range(of: pattern, options: .regularExpression), "“\(word)” in: \(text)", file: file, line: line)
        }
    }
}
