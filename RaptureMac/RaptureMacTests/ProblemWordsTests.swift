import XCTest
@testable import Rapture

/// What a person reads when something goes wrong, and the small pieces of
/// wording the menu, Activity and setup share.
@MainActor
final class ProblemWordsTests: XCTestCase {

    private func words(_ source: ErrorSource, _ message: String) -> ProblemWords {
        ProblemWords(ErrorRecord(source: source, message: message, at: Date()))
    }

    // MARK: - Errors

    func testEveryKindOfErrorHasAHeadlineAReasonAndAButton() {
        for source in ErrorSource.allCases {
            let w = words(source, "The disk is full")
            XCTAssertTrue(w.title.hasSuffix("."), w.title)
            XCTAssertNotNil(w.fix, "\(source) has no way out")
            PlainWords.check(w.title)
            PlainWords.check(w.detail)
        }
    }

    func testAFailedSaveSaysWhyAndWhatHappensNext() {
        let w = words(.capture, "The disk is full")
        XCTAssertEqual(w.title, "A note couldn't be saved.")
        XCTAssertEqual(w.detail, "The disk is full. Rapture tries again every minute.")
        XCTAssertEqual(w.fix, .chooseFolder)
    }

    func testNoRetryPromiseAfterRaptureStoppedTrying() {
        for message in ["\(ProblemWords.stoppedTrying) to save a note from today. Its words are safe in the file a.txt.",
                        "Gave up filing a note from today. Its text is saved in a.txt."] {
            let w = words(.capture, message)
            XCTAssertEqual(w.detail, message)
            XCTAssertEqual(w.fix, .activity, "Activity shows where the file is")
        }
    }

    func testBlockedRepliesStillHaveTheRightButtonAfterARestart() {
        // The permission state is unknown again; the stored error is not.
        for stored in [ProblemWords.repliesBlocked, "Automation permission needed for Messages"] {
            let w = words(.reply, stored)
            XCTAssertEqual(w.fix, .allowReplies, "opening Messages would not help")
            XCTAssertTrue(w.title.contains("can't text you back"))
        }
        XCTAssertEqual(words(.reply, Replier.replyFailed).fix, .openMessages)
    }

    func testErrorsThatDoNotStopNotesSaySo() {
        for source in ErrorSource.allCases where !ProblemWords.stopsNotes(source) && source != .folder {
            XCTAssertTrue(words(source, "x").title.contains("saved"), "\(source) must not sound like a lost note")
        }
    }

    func testTheRawErrorIsKeptForAdvancedAndOldRecordsStillOpen() throws {
        let old = #"{"source":"reply","message":"Reply failed: x","at":0}"#
        let record = try JSONDecoder().decode(ErrorRecord.self, from: Data(old.utf8))
        XCTAssertNil(record.technical)
        XCTAssertEqual(ProblemWords(record).title, "Your note is saved, but the reply didn't go out.")
    }

    func testStateFileWithOldErrorsStillShowsThem() throws {
        let old = #"{"chatDbWatermark":5,"errorRecords":[{"source":"capture","message":"Disk full","at":"2026-10-01T10:00:00Z"}]}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let state = try decoder.decode(PersistedState.self, from: Data(old.utf8))
        XCTAssertEqual(state.errorRecords.map(ProblemWords.init).map(\.title), ["A note couldn't be saved."])
    }

    // MARK: - Other fixed words

    func testNoticesAndPromptsUsePlainWords() {
        let now = Date()
        var all = [
            MenuBarStatus.waitingDetail(queuedCount: 1), MenuBarStatus.waitingDetail(queuedCount: 2),
            MenuBarStatus.stuckInICloud(minutes: 15),
            HandoffEnableFlow.notAllowed(.reminder), HandoffEnableFlow.notAllowed(.event),
            Replier.spooledOffline, Replier.spooledBehind, Replier.replyFailed,
            RelayProcessor.failureWords("2026-12-25T14-32-11Z Budget planning.txt", "The disk is full"),
            BackupHealthPresentation.menuWarning(.atRisk(since: now.addingTimeInterval(-90_000), uncommitted: 1, unpushed: 0), enabled: true) ?? "",
        ]
        for status in [RelayStatus.off, .waitingForFolder, .watching, .waitingForDownload(count: 1), .waitingForDownload(count: 3)] {
            for notes in [MenuBarStatus.IPhoneNotes.fine, .stuck(minutes: 60), .cannotArrive] {
                all.append(RelayWords.status(status, notes: notes).text)
            }
        }
        for status in [AIEngineStatus.active(.apple), .active(.anthropic), .unavailable("Apple Intelligence is off, and no Claude key is saved.")] {
            all.append(AIWords.status(status)?.text ?? "")
        }
        for source in [ActivityEvent.Source.iMessage, .iPhoneApp, .folder, .queue, .app] { all.append(source.displayName) }
        for text in all {
            XCTAssertFalse(text.isEmpty)
            PlainWords.check(text)
        }
    }

    func testWhenNotesFromTheIPhoneAreAProblem() {
        let now = Date()
        func notes(_ relay: RelayStatus, waiting: TimeInterval? = nil, lastSaved: TimeInterval? = nil, both: Bool = false) -> MenuBarStatus.IPhoneNotes {
            MenuBarStatus.iPhoneNotes(
                relay: relay, waitingSince: waiting.map { now.addingTimeInterval(-$0) },
                lastSaved: lastSaved.map { now.addingTimeInterval(-$0) }, usesMessagesToo: both, now: now)
        }
        let day: TimeInterval = 86_400
        XCTAssertEqual(notes(.watching, waiting: 5_000), .fine)
        XCTAssertEqual(notes(.waitingForDownload(count: 1), waiting: 30), .fine)
        XCTAssertEqual(notes(.waitingForDownload(count: 1), waiting: 900), .stuck(minutes: 15))
        XCTAssertEqual(notes(.waitingForFolder), .fine, "a new user has never sent one")
        XCTAssertEqual(notes(.waitingForFolder, lastSaved: 60 * day), .cannotArrive, "it is their only way to send notes")
        XCTAssertEqual(notes(.waitingForFolder, lastSaved: 2 * day, both: true), .cannotArrive)
        XCTAssertEqual(notes(.waitingForFolder, lastSaved: 60 * day, both: true), .fine, "they stopped using the iPhone app")
        XCTAssertEqual(RelayWords.status(.waitingForDownload(count: 1), notes: .fine).text, "1 note is on the way from iCloud.")
        XCTAssertEqual(RelayWords.status(.waitingForDownload(count: 1), notes: .stuck(minutes: 15)).tone, .problem)
    }

    // MARK: - Small pieces

    func testNoteTitlesLoseTheirDate() {
        XCTAssertEqual(NoteWords.title(of: "2026-12-25 Rent is due on the 5th.md"), "Rent is due on the 5th")
        XCTAssertEqual(NoteWords.title(of: "Made a reminder: Call the bank"), "Made a reminder: Call the bank")
        XCTAssertEqual(NoteWords.title(of: "2026-12-25.md"), "2026-12-25", "nothing left to show without it")
        XCTAssertTrue(NoteWords.title(of: "2026-12-25T14-32-11Z.txt").hasPrefix("Note from "))
        XCTAssertTrue(NoteWords.title(of: "2026-12-25T14-32-11Z-2.txt").hasPrefix("Note from "))
    }

    func testAgoNeverSaysInZeroSeconds() {
        let now = Date()
        XCTAssertEqual(NoteWords.ago(now, now: now), "just now")
        XCTAssertEqual(NoteWords.ago(now.addingTimeInterval(5), now: now), "just now")
        XCTAssertNotEqual(NoteWords.ago(now.addingTimeInterval(-600), now: now), "just now")
    }

    func testSentenceEndsOnce() {
        XCTAssertEqual(NoteWords.sentence("The disk is full"), "The disk is full.")
        XCTAssertEqual(NoteWords.sentence("The disk is full. "), "The disk is full.")
        XCTAssertEqual(NoteWords.sentence(""), "")
    }

    func testFoldersAreNamedTheWayAPersonWould() {
        let home = URL(fileURLWithPath: "/Users/anna")
        func place(_ path: String) -> String { FolderWords.place(of: URL(fileURLWithPath: path), home: home) }
        XCTAssertEqual(place("/Users/anna/Documents/Rapture Notes"), "in Documents")
        XCTAssertEqual(place("/Users/anna/Documents/My Notes/Rapture Inbox"), "in Documents > My Notes")
        XCTAssertEqual(place("/Users/anna/Notes"), "in your home folder")
        XCTAssertEqual(place("/Users/anna/Library/Mobile Documents/com~apple~CloudDocs/Rapture Inbox"), "in iCloud Drive")
        XCTAssertEqual(place("/Users/anna/Library/CloudStorage/Dropbox/Rapture Inbox"), "in Dropbox")
        XCTAssertEqual(place("/Users/anna/Library/CloudStorage/GoogleDrive-a@example.com/My Drive/Rapture Inbox"), "in Google Drive")
        XCTAssertEqual(place("/Volumes/Backup/Notes"), "on the drive Backup")
        XCTAssertEqual(place("/Volumes/Backup/Obsidian/Notes"), "in Obsidian, on the drive Backup")
    }
}
