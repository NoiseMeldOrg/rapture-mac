import XCTest
@testable import Rapture

/// Reading an undelivered file is the one way that is known to make iCloud
/// bring it. The relay watcher does that for notes from the iPhone, off the
/// main thread, a few at a time, and not for notes that are saved already.
///
/// A named pipe stands in for such a file: whoever opens it waits, and the
/// other end can tell that somebody did.
@MainActor
final class RelayFetchTests: XCTestCase {

    private let fm = FileManager.default
    private var relay: URL!

    override func setUpWithError() throws {
        relay = fm.temporaryDirectory.appendingPathComponent("fetch-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: relay, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Lets every reader go that is still waiting.
        for name in (try? fm.contentsOfDirectory(atPath: relay.path)) ?? [] { _ = isBeingRead(name) }
        try? fm.removeItem(at: relay)
    }

    // MARK: - Stand-ins

    private func pipe(_ name: String) {
        XCTAssertEqual(mkfifo(relay.appendingPathComponent(name).path, 0o600), 0)
    }

    /// True when somebody has the pipe open for reading. Asking lets them go.
    private func isBeingRead(_ name: String) -> Bool {
        let end = open(relay.appendingPathComponent(name).path, O_WRONLY | O_NONBLOCK)
        guard end >= 0 else { return false }
        close(end)
        return true
    }

    /// Every file is away, and macOS takes the request for it and does nothing.
    /// (With `CloudFiles.live` this test would prove nothing: macOS refuses the
    /// request for a file outside iCloud, and the other way of asking, which is
    /// used then, opens the file.)
    private let away = CloudFiles(isUndelivered: { _ in true }, ask: { _ in })

    private func watch(_ body: () async throws -> Void) async rethrows {
        let watcher = RelayWatcher(folder: relay, cloud: away)
        let stream = watcher.batches(enabledProvider: { true }, onStatus: { _ in })
        let reader = Task { for await _ in stream {} }
        defer { watcher.stop(); reader.cancel() }
        try await body()
    }

    // MARK: - It is read

    func testAnUndeliveredNoteIsReadWhileTheAppStaysAwake() async throws {
        let name = "2026-12-25T10-00-00Z Garden.txt"
        pipe(name)
        try await watch {
            let start = Date()
            var isRead = false, longestPause: TimeInterval = 0
            while !isRead, Date().timeIntervalSince(start) < 1 {
                let before = Date()
                try await Task.sleep(for: .milliseconds(20))
                longestPause = max(longestPause, Date().timeIntervalSince(before))
                isRead = isBeingRead(name)
            }
            XCTAssertTrue(isRead, "nobody opened it within a second, so nothing makes iCloud bring it")
            XCTAssertLessThan(longestPause, 0.5, "the main thread is free")
        }
    }

    /// Only the relay. A folder move asks for every note that is away, which
    /// can be thousands.
    func testAFileOfTheNotesFolderIsOnlyAskedFor() async {
        pipe("2026-12-25 Garden.md")
        do {
            _ = try await away.read(relay.appendingPathComponent("2026-12-25 Garden.md"))
            XCTFail("it is away")
        } catch {}
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(isBeingRead("2026-12-25 Garden.md"))
    }

    // MARK: - Many at once

    private func week(_ count: Int) -> [String] {
        (0..<count).map { String(format: "2026-12-%02dT%02d-%02d-00Z Note.txt", 1 + $0 / 24, $0 % 24, $0 % 60) }
    }

    func testOfManyFilesFourAreReadAtATimeTheNewestFirst() async {
        let names = week(95)
        names.forEach(pipe)
        let fetcher = RelayFetcher()
        fetcher.fetch(names, arrivals: [], in: relay, cloud: away)
        fetcher.fetch(names, arrivals: [], in: relay, cloud: away) // the next scan
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(names.filter(isBeingRead), Array(names.suffix(4)))
        // Those four are through, so the next four get their turn.
        try? await Task.sleep(for: .milliseconds(300))
        fetcher.fetch(names, arrivals: [], in: relay, cloud: away)
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(names.filter(isBeingRead), Array(names.dropLast(4).suffix(4)))
    }

    func testWhenNoneComesTheReadsThatHangAreLimited() {
        let names = week(95), fetcher = RelayFetcher(), start = Date()
        var taken: [String] = []
        for scan in 0..<720 { // an hour of scans, and no read ever ends
            taken += fetcher.take(from: names, arrivals: [], now: start.addingTimeInterval(Double(scan) * 5))
        }
        XCTAssertEqual(taken, Array(names.reversed().prefix(12)), "twelve threads, not ninety-five")

        // A new note still gets its turn at once.
        let new = "2026-12-25T18-00-00Z New.txt", later = start.addingTimeInterval(3_605)
        XCTAssertEqual(fetcher.take(from: names + [new], arrivals: [new], now: later), [new])
        // One that comes makes room for the next.
        fetcher.ended(new)
        fetcher.ended(taken[0])
        XCTAssertEqual(fetcher.take(from: names, arrivals: [], now: later).count, 1)
    }

    func testAWeekThatArrivesAtOnceIsLimitedToo() {
        let names = week(95), fetcher = RelayFetcher(), start = Date()
        var taken = 0
        for scan in 0..<720 { taken += fetcher.take(from: names, arrivals: Set(names), now: start.addingTimeInterval(Double(scan) * 5)).count }
        XCTAssertEqual(taken, 24)
    }

    func testAFileThatDidNotComeIsTriedAgainAfterAMinuteBehindTheOthers() {
        let names = week(6), fetcher = RelayFetcher(), start = Date()
        let first = fetcher.take(from: names, arrivals: [], now: start)
        first.forEach(fetcher.ended)
        XCTAssertEqual(fetcher.take(from: names, arrivals: [], now: start.addingTimeInterval(5)), Array(names.prefix(2).reversed()))
        XCTAssertEqual(fetcher.take(from: names, arrivals: [], now: start.addingTimeInterval(55)), [])
        XCTAssertEqual(fetcher.take(from: names, arrivals: [], now: start.addingTimeInterval(61)), first)
    }

    // MARK: - Saved already

    private let garden = "2026-12-25T10-00-00Z Garden.txt", meetingId = "0C6B2A4E-9F1D-4E51-A7C3-2B8D5E9F1A10"

    private func app() -> AppState {
        let app = AppState(supportDirectory: relay.appendingPathComponent(".support"))
        let notes = relay.appendingPathComponent(".notes", isDirectory: true)
        try? fm.createDirectory(at: notes, withIntermediateDirectories: true)
        app.settings.update { $0.outputFolder = notes; $0.triageMode = .full }
        return app
    }

    private func processor(_ app: AppState) -> RelayProcessor {
        RelayProcessor(appState: app, filer: RelayFiler(), ledger: RelayFiledLedger(stateStore: app.state), triageLedger: TriageLedger(stateStore: app.state))
    }

    /// Saves a file that is here, as every day, and returns its date.
    private func save(_ words: String, with processor: RelayProcessor) async throws -> Date {
        let url = relay.appendingPathComponent(garden)
        try words.write(to: url, atomically: true, encoding: .utf8)
        let date = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        await processor.process(batch: RelayScanBatch(
            candidates: [RelayCandidate(txtURL: url, audioURL: nil, relayFilename: garden, baseName: String(garden.dropLast(4)))], orphanAudio: []))
        XCTAssertFalse(fm.fileExists(atPath: url.path), "saved, and gone from the relay")
        return date
    }

    func testASavedNoteIsNotBroughtAgain() async throws {
        let processor = processor(app())
        XCTAssertEqual(processor.alreadySaved([garden: Date()]), [], "a new one is")
        let date = try await save("about the garden", with: processor)
        XCTAssertEqual(processor.alreadySaved([garden: date]), [garden])
        XCTAssertEqual(processor.alreadySaved([garden: Date().addingTimeInterval(600)]), [garden], "sent again: it would be ignored")
        XCTAssertEqual(processor.alreadySaved([garden: nil]), [garden])
    }

    func testOfAMeetingOnlyTheSavedVersionIsNotBroughtAgain() async throws {
        let app = app()
        let date = try await save("<!-- rapture-meeting id=\(meetingId) part=transcript -->\nwe talked", with: processor(app))
        // As after a restart, with the date read back from the disk.
        let later = processor(AppState(supportDirectory: relay.appendingPathComponent(".support")))
        XCTAssertEqual(later.alreadySaved([garden: date]), [garden])
        XCTAssertEqual(later.alreadySaved([garden: date.addingTimeInterval(-300)]), [], "another version, whatever its date says")
        XCTAssertEqual(later.alreadySaved([garden: date.addingTimeInterval(300)]), [], "a new summary under the old garden")
        XCTAssertEqual(later.alreadySaved([garden: nil]), [], "in doubt it is brought")
    }

    func testEntriesOfOlderVersions() {
        let saved = Date()
        func only(_ file: String, _ date: Date?, meeting: Bool = false) -> Bool {
            RelayFiledLedger.isOnlyACopy(RelayFiledEntry(relayFilename: file, filedAt: saved), date: date, isKnownMeeting: meeting)
        }
        XCTAssertTrue(only(garden, saved.addingTimeInterval(-60)))
        XCTAssertFalse(only(garden, saved.addingTimeInterval(60)), "written after it was saved")
        XCTAssertFalse(only(garden, saved.addingTimeInterval(-60), meeting: true), "a meeting may have a new summary")
        XCTAssertTrue(only("2026-12-25T10-00-00Z Garden.m4a", saved.addingTimeInterval(60)))
    }

    func testTheWatcherLeavesASavedNoteAloneAndDoesNotCallItMissing() async throws {
        let other = "2026-12-25T11-00-00Z New.txt"
        pipe(garden)
        pipe(other)
        let watcher = RelayWatcher(folder: relay, cloud: away)
        var statuses: [RelayStatus] = []
        let saved = garden
        let stream = watcher.batches(
            enabledProvider: { true }, alreadySaved: { files in files.keys.contains(saved) ? [saved] : [] },
            onStatus: { status in await MainActor.run { statuses.append(status) } })
        let reader = Task { for await _ in stream {} }
        defer { watcher.stop(); reader.cancel() }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(isBeingRead(other))
        XCTAssertFalse(isBeingRead(garden))
        XCTAssertEqual(statuses, [.waitingForDownload(count: 1)])
    }
}
