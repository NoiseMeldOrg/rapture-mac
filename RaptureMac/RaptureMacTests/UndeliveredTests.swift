import XCTest
@testable import Rapture

/// Files that iCloud lists but has not delivered. They stand there under their
/// own name, and reading one can take for ever. Rapture leaves them alone, asks
/// for them, says so, and never waits for one on the main thread.
///
/// macOS sets the flag of such a file itself and lets nobody else set it. So
/// two stand-ins are used, both in a temporary folder: a `CloudFiles` that says
/// which files are away, and a named pipe, which blocks whoever reads it.
@MainActor
final class UndeliveredTests: XCTestCase {

    private let fm = FileManager.default
    private var root: URL!
    private var relay: URL!
    private var notes: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("away-\(UUID().uuidString)", isDirectory: true)
        relay = root.appendingPathComponent("Relay", isDirectory: true)
        notes = root.appendingPathComponent("Rapture Notes", isDirectory: true)
        for dir in [relay, notes] { try fm.createDirectory(at: dir!, withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    // MARK: - Stand-ins

    private final class Cloud: @unchecked Sendable {
        private let lock = NSLock()
        private var awayNames: Set<String> = []
        private var askedNames: [String] = []
        nonisolated init() {}
        nonisolated var away: Set<String> {
            get { lock.withLock { awayNames } }
            set { lock.withLock { awayNames = newValue } }
        }
        nonisolated var asked: [String] { lock.withLock { askedNames } }
        nonisolated func files(limit: TimeInterval = 5) -> CloudFiles {
            CloudFiles(
                isUndelivered: { [self] url in away.contains(url.lastPathComponent) },
                ask: { [self] url in lock.withLock { askedNames.append(url.lastPathComponent) } },
                limit: limit)
        }
    }

    /// A file nobody can read, until `free` is called.
    private final class StuckFile {
        let url: URL
        private let timer = DispatchSource.makeTimerSource(queue: .global())
        init(_ url: URL) {
            self.url = url
            XCTAssertEqual(mkfifo(url.path, 0o600), 0)
        }
        func free(after delay: TimeInterval = 0) {
            let path = url.path
            timer.schedule(deadline: .now() + delay, repeating: 0.05)
            timer.setEventHandler {
                let end = open(path, O_WRONLY | O_NONBLOCK)
                if end >= 0 { _ = write(end, "late", 4); close(end) }
            }
            timer.resume()
        }
        deinit { timer.cancel() }
    }

    private func app() -> AppState {
        let app = AppState(supportDirectory: root.appendingPathComponent("Support"))
        app.settings.update { $0.outputFolder = notes; $0.triageMode = .full }
        app.permissionState = .ok
        return app
    }

    private func processor(_ app: AppState, _ cloud: CloudFiles = .live, clock: @escaping @Sendable () -> Date = { Date() }) -> RelayProcessor {
        RelayProcessor(
            appState: app, filer: RelayFiler(cloud: cloud), ledger: RelayFiledLedger(stateStore: app.state),
            triageLedger: TriageLedger(stateStore: app.state), cloud: cloud, clock: clock)
    }

    @discardableResult
    private func put(_ name: String, _ words: String, in folder: URL? = nil) throws -> URL {
        let url = (folder ?? relay).appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try words.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func batch(_ name: String, audio: Bool = false) -> RelayScanBatch {
        RelayScanBatch(candidates: [RelayCandidate(
            txtURL: relay.appendingPathComponent(name + ".txt"), audioURL: audio ? relay.appendingPathComponent(name + ".m4a") : nil,
            relayFilename: name + ".txt", baseName: name)], orphanAudio: [])
    }

    private func saved() -> [String] {
        (fm.enumerator(atPath: notes.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".md") }.sorted()
    }

    private let one = "2026-12-25T10-00-00Z Garden", meetingId = "0C6B2A4E-9F1D-4E51-A7C3-2B8D5E9F1A10"

    // MARK: - The app never freezes

    /// Runs `work` and checks that the main thread is free meanwhile.
    private func assertTheAppStaysAwake(_ what: String, _ work: @escaping @MainActor () async -> Void, line: UInt = #line) async {
        let start = Date()
        let working = Task { await work() }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1, "the main thread waited for \(what)", line: line)
        await working.value
    }

    func testANoteThatNeverComesDoesNotFreezeTheApp() async {
        let stuck = StuckFile(relay.appendingPathComponent(one + ".txt"))
        stuck.free(after: 2)
        let processor = processor(app())
        await assertTheAppStaysAwake("a note") { [self] in await processor.process(batch: batch(one)) }
    }

    /// A pipe can't stand in for a recording, because copying one doesn't read
    /// it. So this checks the two things that keep a recording from freezing
    /// the app: one that is away is not even opened, and a copy, which can take
    /// long, runs somewhere else.
    func testARecordingIsNeverWaitedForOnTheMainThread() async throws {
        let recording = try put(one + ".m4a", "sound")
        let cloud = Cloud()
        cloud.away = [one + ".m4a"]
        let copied = await cloud.files().copy(from: recording, to: notes.appendingPathComponent("x.m4a"))
        XCTAssertFalse(copied)
        XCTAssertEqual(cloud.asked, [one + ".m4a"])
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: notes.path).isEmpty)
        let onMain = await PatientRead.toTheEnd { Thread.isMainThread }
        XCTAssertFalse(onMain)
    }

    func testAnEarlierMeetingNoteThatNeverComesDoesNotFreezeTheApp() async throws {
        try put(one + ".txt", "<!-- rapture-meeting id=\(meetingId) part=transcript -->\nwe talked")
        try fm.createDirectory(at: notes.appendingPathComponent("Meetings"), withIntermediateDirectories: true)
        let stuck = StuckFile(notes.appendingPathComponent("Meetings/2026-01-01 Old.md"))
        stuck.free(after: 2)
        let processor = processor(app())
        await assertTheAppStaysAwake("an old meeting note") { [self] in await processor.process(batch: batch(one)) }
    }

    func testAReadThatWaitsAfterAllIsGivenUpAndTriedAgain() async throws {
        let stuck = StuckFile(relay.appendingPathComponent(one + ".txt"))
        let app = app()
        await processor(app, Cloud().files(limit: 0.1)).process(batch: batch(one))
        XCTAssertEqual(app.errors.first?.message, "“Garden” couldn't be saved. iCloud hasn't delivered it yet. Rapture tries again every minute.")
        XCTAssertTrue(saved().isEmpty)
        stuck.free()
    }

    // MARK: - Like a placeholder

    func testAnUndeliveredFileIsNeverReady() {
        let txt = one + ".txt", m4a = one + ".m4a", now = Date()
        let longAgo = [txt: now.addingTimeInterval(-86_400), m4a: now.addingTimeInterval(-86_400)]

        var plan = RelayWatcher.plan(entries: [txt], undelivered: [txt], firstSeen: longAgo, now: now)
        XCTAssertTrue(plan.readyTxt.isEmpty)
        XCTAssertEqual(plan.placeholdersToNudge, [txt])
        XCTAssertEqual(plan.newFirstSeen[txt], longAgo[txt], "it keeps counting since when it is stuck")

        plan = RelayWatcher.plan(entries: [txt, m4a], undelivered: [txt], firstSeen: longAgo, now: now)
        XCTAssertTrue(plan.orphanAudio.isEmpty, "its words are still on the way")

        plan = RelayWatcher.plan(entries: [txt, m4a], undelivered: [m4a], firstSeen: [:], now: now)
        XCTAssertTrue(plan.readyTxt.isEmpty, "the recording gets its two minutes")
        plan = RelayWatcher.plan(entries: [txt, m4a], undelivered: [m4a], firstSeen: longAgo, now: now)
        XCTAssertEqual(plan.readyTxt, [.init(name: txt, audioName: nil)], "then the words are saved without it")

        plan = RelayWatcher.plan(entries: [txt, m4a], undelivered: [m4a.uppercased()], firstSeen: longAgo, now: now)
        XCTAssertEqual(plan.readyTxt, [.init(name: txt, audioName: m4a)], "one that is there is not held up")
    }

    func testTheWatcherAsksForItSaysSoAndLeavesItAlone() async throws {
        try put(one + ".txt", "about the garden")
        let cloud = Cloud()
        cloud.away = [one + ".txt"]
        let watcher = RelayWatcher(folder: relay, cloud: cloud.files())
        let app = app()
        var batches = 0
        let stream = watcher.batches(
            enabledProvider: { true },
            onStatus: { status in await MainActor.run { app.relayStatus = status } },
            onWaitingSince: { date in await MainActor.run { app.relayWaitingSince = date } })
        let reader = Task { for await _ in stream { batches += 1 } }
        for _ in 0..<200 where app.relayWaitingSince == nil { try await Task.sleep(for: .milliseconds(10)) }
        watcher.stop()
        reader.cancel()
        XCTAssertEqual(app.relayStatus, .waitingForDownload(count: 1))
        XCTAssertEqual(cloud.asked, [one + ".txt"])
        XCTAssertEqual(batches, 0)

        // And that is what brings up the line in the menu.
        app.state.update { $0.lastCaptureAt = Date() }
        app.relayWaitingSince = Date().addingTimeInterval(-15 * 60)
        XCTAssertEqual(app.statusLine.primary, "A note from your iPhone hasn't arrived.")
    }

    func testANoteThatWentAwayAgainIsLeftAloneAndSavedOnceItIsThere() async throws {
        try put(one + ".txt", "about the garden")
        let cloud = Cloud(), app = app()
        cloud.away = [one + ".txt"]
        let processor = processor(app, cloud.files())
        await processor.process(batch: batch(one))
        XCTAssertTrue(saved().isEmpty)
        XCTAssertTrue(app.errors.isEmpty, "waiting for iCloud is not an error")
        XCTAssertEqual(cloud.asked, [one + ".txt"])
        XCTAssertTrue(fm.fileExists(atPath: relay.appendingPathComponent(one + ".txt").path))

        cloud.away = []
        await processor.process(batch: batch(one))
        XCTAssertEqual(saved(), ["Notes/2026-12-25 Garden.md"])
        XCTAssertFalse(fm.fileExists(atPath: relay.appendingPathComponent(one + ".txt").path))
    }

    func testAMeetingThatIsAwayIsNotTakenForAnOrdinaryNote() async throws {
        try put(one + ".txt", "<!-- rapture-meeting id=\(meetingId) part=transcript -->\nwe talked")
        let cloud = Cloud(), app = app()
        cloud.away = [one + ".txt"]
        let processor = processor(app, cloud.files())
        await processor.process(batch: batch(one))
        cloud.away = []
        await processor.process(batch: batch(one))
        XCTAssertEqual(saved(), ["Meetings/2026-12-25 Garden.md"])
    }

    // MARK: - Recordings

    func testARecordingShowsUpOnlyWhenItIsComplete() async throws {
        let recording = try put(one + ".m4a", "all of it")
        let copy = notes.appendingPathComponent("Garden.m4a")
        // Left by a copy that was cut off when the app quit.
        try put(".Garden.m4a.rapture-unfinished", "ha", in: notes)
        let done = await CloudFiles.live.copy(from: recording, to: copy)
        XCTAssertTrue(done)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "all of it")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: notes.path), ["Garden.m4a"], "nothing unfinished stays")

        try "mine".write(to: copy, atomically: true, encoding: .utf8)
        let again = await CloudFiles.live.copy(from: recording, to: copy)
        XCTAssertFalse(again)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "mine", "never over an existing file")
    }

    func testARecordingThatIsAwayJoinsItsNoteLater() async throws {
        try put(one + ".txt", "about the garden")
        try put(one + ".m4a", "sound")
        let cloud = Cloud(), app = app()
        let processor = processor(app, cloud.files())
        await processor.process(batch: batch(one)) // text only, as after two minutes
        cloud.away = [one + ".m4a"]
        let orphan = RelayScanBatch(candidates: [], orphanAudio: [relay.appendingPathComponent(one + ".m4a")])
        await processor.process(batch: orphan)
        XCTAssertTrue(fm.fileExists(atPath: relay.appendingPathComponent(one + ".m4a").path), "it stays until it is saved")
        cloud.away = []
        let later = RelayProcessor(
            appState: app, filer: RelayFiler(cloud: cloud.files()), ledger: RelayFiledLedger(stateStore: app.state),
            triageLedger: TriageLedger(stateStore: app.state), cloud: cloud.files())
        await later.process(batch: orphan)
        XCTAssertTrue(fm.fileExists(atPath: notes.appendingPathComponent("Notes/2026-12-25 Garden/\(one).m4a").path))
        XCTAssertFalse(fm.fileExists(atPath: relay.appendingPathComponent(one + ".m4a").path))
    }

    // MARK: - Meetings, with earlier notes in iCloud only

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time = Date()
        nonisolated init() {}
        nonisolated var now: Date { lock.withLock { time } }
        nonisolated func aMinuteLater() { lock.withLock { time += 61 } }
    }

    func testAMeetingWaitsForEarlierMeetingNotesButNotForEver() async throws {
        try put(one + ".txt", "<!-- rapture-meeting id=\(meetingId) part=transcript -->\nwe talked")
        try put("2026-01-01 Old.md", "---\nmeeting_id: \(meetingId)\n---\n", in: notes.appendingPathComponent("Meetings"))
        let cloud = Cloud(), app = app(), clock = Clock()
        cloud.away = ["2026-01-01 Old.md"]
        let processor = processor(app, cloud.files(), clock: { clock.now })
        await processor.process(batch: batch(one))
        XCTAssertEqual(saved(), ["Meetings/2026-01-01 Old.md"], "that one may be this meeting's")
        XCTAssertEqual(cloud.asked, ["2026-01-01 Old.md"])
        XCTAssertEqual(app.errors.first?.message, "“Garden” couldn't be saved. iCloud hasn't delivered your earlier meeting notes yet. Rapture tries again every minute.")

        for _ in 0..<9 { clock.aMinuteLater(); await processor.process(batch: batch(one)) }
        XCTAssertEqual(saved().count, 1)
        clock.aMinuteLater()
        await processor.process(batch: batch(one))
        XCTAssertEqual(saved(), ["Meetings/2026-01-01 Old.md", "Meetings/2026-12-25 Garden.md"], "saved after ten minutes in any case")
    }

    func testAMeetingFindsItsNoteOnceItIsThere() async throws {
        try put(one + ".txt", "<!-- rapture-meeting id=\(meetingId) part=transcript -->\nwe talked")
        try put("2026-01-01 Old.md", "---\nmeeting_id: \(meetingId)\n---\n", in: notes.appendingPathComponent("Meetings"))
        let cloud = Cloud(), app = app(), clock = Clock()
        cloud.away = ["2026-01-01 Old.md"]
        let processor = processor(app, cloud.files(), clock: { clock.now })
        await processor.process(batch: batch(one))
        cloud.away = []
        clock.aMinuteLater()
        await processor.process(batch: batch(one))
        XCTAssertEqual(saved(), ["Meetings/2026-01-01 Old.md"], "one meeting, one note")
        XCTAssertFalse(fm.fileExists(atPath: relay.appendingPathComponent(one + ".txt").path))
    }

    func testANoteThatCannotBeReadIsNotRewritten() async throws {
        try put(one + ".txt", "<!-- rapture-meeting id=\(meetingId) part=transcript -->\nwe talked")
        let cloud = Cloud(), app = app(), clock = Clock()
        let processor = processor(app, cloud.files(), clock: { clock.now })
        await processor.process(batch: batch(one))
        let note = notes.appendingPathComponent("Meetings/2026-12-25 Garden.md")
        try (String(contentsOf: note, encoding: .utf8) + "\nmy own words\n").write(to: note, atomically: true, encoding: .utf8)

        try put(one + ".txt", "<!-- rapture-meeting id=\(meetingId) part=summary -->\nthe summary")
        cloud.away = ["2026-12-25 Garden.md"]
        await processor.process(batch: batch(one))
        XCTAssertTrue(try String(contentsOf: note, encoding: .utf8).contains("my own words"))
        XCTAssertTrue(fm.fileExists(atPath: relay.appendingPathComponent(one + ".txt").path), "the summary waits")
        XCTAssertEqual(app.errors.first?.message, "“Garden” couldn't be saved. iCloud hasn't delivered “Garden” yet. Rapture tries again every minute.")

        cloud.away = []
        clock.aMinuteLater()
        await processor.process(batch: batch(one))
        XCTAssertTrue(try String(contentsOf: note, encoding: .utf8).contains("the summary"))
        let kept = notes.appendingPathComponent("Meetings/2026-12-25 Garden/Your edits before the summary.md")
        XCTAssertTrue(try String(contentsOf: kept, encoding: .utf8).contains("my own words"))
    }

    // MARK: - Sorting, late photos, moving the folder

    func testATextFileInTheNotesFolderIsSortedOnceItIsThere() async throws {
        try put("shopping.txt", "milk and bread", in: notes)
        let cloud = Cloud(), app = app()
        cloud.away = ["shopping.txt"]
        let entries = TriageWatcher.scanEntries(in: notes, cloud: cloud.files())
        let longAgo = ["shopping.txt": Date().addingTimeInterval(-600)], sizes = ["shopping.txt": entries[0].size]
        let plan = TriageWatcher.plan(entries: entries, firstSeen: longAgo, previousSizes: sizes, now: Date())
        XCTAssertTrue(plan.ready.isEmpty)
        XCTAssertEqual(plan.placeholdersToNudge, ["shopping.txt"])

        let clock = Clock()
        let sorter = TriageProcessor(appState: app, ledger: TriageLedger(stateStore: app.state), cloud: cloud.files(), clock: { clock.now })
        let batch = TriageScanBatch(candidates: [TriageCandidate(filename: "shopping.txt")])
        await sorter.process(batch: batch)
        XCTAssertTrue(saved().isEmpty)
        cloud.away = []
        clock.aMinuteLater()
        await sorter.process(batch: batch)
        XCTAssertEqual(saved().count, 1)
    }

    func testAFolderWithNotesInTheCloudOnlyIsNotMovedHalfway() throws {
        try put("Notes/a.md", "here", in: notes)
        try put("Notes/b.md", "away", in: notes)
        try put("Old/c.md", "in a folder that is away", in: notes)
        let cloud = Cloud(), new = root.appendingPathComponent("New")
        cloud.away = ["b.md", "Old"]
        let migrator = OutputFolderMigrator(cloud: cloud.files())
        XCTAssertThrowsError(try migrator.migrate(from: notes, to: new)) {
            XCTAssertEqual($0.localizedDescription, "2 files are in the cloud only and not on this Mac yet. Rapture asked for them. Try again in a few minutes.")
        }
        XCTAssertEqual(Set(cloud.asked), ["b.md", "Old"])
        XCTAssertEqual(saved(), ["Notes/a.md", "Notes/b.md", "Old/c.md"], "nothing moved")
        XCTAssertFalse(fm.fileExists(atPath: new.path))

        cloud.away = []
        try migrator.migrate(from: notes, to: new)
        XCTAssertTrue(fm.fileExists(atPath: new.appendingPathComponent("Notes/b.md").path))
    }

    func testWithinOneCloudFolderAMoveIsOnlyANewName() {
        let home = URL(fileURLWithPath: "/Users/anna")
        func stays(_ a: String, _ b: String) -> Bool {
            OutputFolderMigrator.staysInItsCloud(home.appendingPathComponent(a), home.appendingPathComponent(b), home: home)
        }
        XCTAssertTrue(stays("Documents/Rapture Notes", "Library/Mobile Documents/com~apple~CloudDocs/Notes"))
        XCTAssertTrue(stays("Library/CloudStorage/Dropbox/A", "Library/CloudStorage/Dropbox/B"))
        XCTAssertFalse(stays("Library/CloudStorage/Dropbox/A", "Library/CloudStorage/OneDrive/A"))
        XCTAssertFalse(stays("Library/Mobile Documents/com~apple~CloudDocs/Notes", "Notes"))
        XCTAssertFalse(stays("Notes", "Other"))
        XCTAssertFalse(OutputFolderMigrator.staysInItsCloud(URL(fileURLWithPath: "/Volumes/Disk/A"), URL(fileURLWithPath: "/Volumes/Disk/B"), home: home))
    }

    func testAnOrdinaryFileIsThere() throws {
        let file = try put("here.txt", "words")
        XCTAssertFalse(CloudFiles.live.isUndelivered(file))
        XCTAssertFalse(CloudFiles.live.isUndelivered(root.appendingPathComponent("nothing.txt")))
    }
}
