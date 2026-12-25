import XCTest
@testable import Rapture

/// Before an update restarts the app: each kind of work finishes what it has in
/// hand, starts nothing new, loses nothing, and does nothing twice afterwards.
@MainActor
final class WorkInHandTests: XCTestCase {

    private let fm = FileManager.default
    private var root: URL!
    private var notes: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("work-\(UUID().uuidString)", isDirectory: true)
        notes = root.appendingPathComponent("Notes Folder", isDirectory: true)
        try fm.createDirectory(at: notes.appendingPathComponent("Links"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    /// The same files again, as after a restart.
    private func app() -> AppState {
        let app = AppState(supportDirectory: root.appendingPathComponent("Support"))
        app.settings.update {
            $0.outputFolder = notes
            $0.replyMode = .off
            $0.linkEnrichmentEnabled = true
        }
        app.permissionState = .ok
        return app
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    // MARK: - The tracker

    func testIdleOnlyWhenEveryKindIsDone() async {
        let work = WorkInHand()
        var idle = false
        work.begin(.notes); work.begin(.notes); work.begin(.links)
        let waiter = Task { await work.whenIdle(); idle = true }
        work.end(.notes); work.end(.links)
        await Task.yield()
        XCTAssertFalse(idle, "one note is left")
        work.end(.notes)
        await waiter.value
        XCTAssertTrue(idle && work.isIdle)
        work.end(.notes)
        XCTAssertTrue(work.isIdle, "one too many changes nothing")
    }

    func testAJobThatThrowsIsStillOver() async {
        struct Oops: Error {}
        let work = WorkInHand()
        try? await work.during(.links) { throw Oops() }
        XCTAssertTrue(work.isIdle)
    }

    // MARK: - Texts

    /// Saves a note only when told to.
    private final class SlowWriter: FileWriting, @unchecked Sendable {
        var started: [Int64] = []
        var mayFinish = false
        let folder: URL
        init(_ folder: URL) { self.folder = folder }
        func write(_ captured: CapturedMessage, to _: URL, mode _: TriageMode) async -> WriteResult {
            started.append(captured.event.rowid)
            while !mayFinish { try? await Task.sleep(for: .milliseconds(2)) }
            return WriteResult(outcome: .success(folder.appendingPathComponent("\(captured.event.rowid).md")), failedAttachments: [])
        }
    }
    private final class Silent: AppleScriptSending, NotificationDispatching, @unchecked Sendable {
        func send(text _: String, toChatGuid _: String) async throws {}
        func send(title _: String, body _: String) async {}
    }

    private func texts(_ app: AppState, _ writer: FileWriting) -> BatchProcessor {
        let echo = EchoGuard(stateStore: app.state), silent = Silent()
        return BatchProcessor(
            appState: app, writer: writer,
            replier: Replier(sender: silent, echoGuard: echo, notifications: silent, stateStore: app.state, appState: app, prePromptHandler: { true }),
            echoGuard: echo, contentDedupCache: ContentDedupCache(stateStore: app.state),
            spool: SpoolStore(directory: root.appendingPathComponent("Spool"), stateStore: app.state),
            destinationGuard: DestinationGuard(directoryExists: { _ in true }, isVolumeRoot: { _ in true }),
            selfHandlesProvider: { ["me@example.com"] }, selfChatGuidProvider: { nil },
            advanceWatermark: { row in app.state.update { $0.chatDbWatermark = max($0.chatDbWatermark, row) } })
    }

    private func text(_ row: Int64) -> MessageEvent {
        MessageEvent(
            rowid: row, guid: "g\(row)", text: "note number \(row)", attributedBody: nil, dateAppleNs: row * 1_000_000_000,
            isFromMe: false, cacheHasAttachments: false, service: "iMessage",
            handleId: "me@example.com", chatGuid: "iMessage;-;me@example.com", chatStyle: 45, attachments: [])
    }

    func testTheNoteInHandIsSavedAndTheRestWaitForTheRestart() async {
        let before = app(), writer = SlowWriter(notes)
        let processor = texts(before, writer)
        let batch = (1...4).map { text(Int64($0)) }
        let running = Task { await before.work.during(.notes) { await processor.process(batch: batch) } }
        await wait { writer.started == [1] }
        before.work.stopTakingWork()
        XCTAssertFalse(before.work.isIdle)
        writer.mayFinish = true
        let outcome = await running.value
        XCTAssertEqual(writer.started, [1], "no second note was started")
        XCTAssertEqual(outcome.successCount, 1)
        await processor.repliesDone()
        XCTAssertTrue(before.work.isIdle)
        XCTAssertEqual(before.state.state.chatDbWatermark, 1, "the other three are still to come")

        // After the restart the same texts are reported from the watermark on.
        let after = app(), next = SlowWriter(notes)
        next.mayFinish = true
        _ = await texts(after, next).process(batch: batch.filter { $0.rowid > after.state.state.chatDbWatermark })
        XCTAssertEqual(next.started, [2, 3, 4])
    }

    // MARK: - Links

    private func link(_ name: String) throws -> URL {
        let url = notes.appendingPathComponent("Links/\(name).md")
        try "---\ntype: article-link\nraw_media: https://example.com/\(name)\n---\n\nhttps://example.com/\(name)\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func links(_ app: AppState, _ fetcher: FakeLinkFetcher, sleeper: @escaping @Sendable (TimeInterval) async -> Void = { _ in }) -> LinkEnrichmentService {
        LinkEnrichmentService(
            appState: app, fetcher: fetcher, ledger: EnrichedLinkLedger(stateStore: app.state),
            triageLedger: TriageLedger(stateStore: app.state), retrySpacing: [30, 120], sleeper: sleeper)
    }

    private func echo(_ name: String) -> LinkNoteEcho {
        LinkNoteEcho(type: .articleLink, rawMedia: "https://example.com/\(name)", capturedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testLinksThatWereNotFetchedGoOnAfterTheRestart() async throws {
        let before = app(), offline = FakeLinkFetcher(behavior: .error(.network("offline")))
        // The first try fails; the wait for the next one is where the update comes.
        let service = links(before, offline, sleeper: { _ in try? await Task.sleep(for: .milliseconds(80)) })
        for name in ["one", "two"] { service.noteFiled(noteURL: try link(name), in: notes, echo: echo(name)) }
        await wait { offline.totalCalls == 1 && before.work.isIdle }
        XCTAssertTrue(before.work.isIdle, "waiting for the next try is not work in hand")
        before.work.stopTakingWork()
        service.saveForRestart()
        // A note that was in hand brings a third one along.
        service.noteFiled(noteURL: try link("three"), in: notes, echo: echo("three"))
        await service.awaitIdle()
        XCTAssertEqual(offline.totalCalls, 1, "no new try")

        let after = app(), online = FakeLinkFetcher()
        XCTAssertEqual(after.state.state.pendingLinkJobs.map(\.fingerprint).count, 3)
        let next = links(after, online)
        next.resume()
        await next.awaitIdle()
        XCTAssertEqual(online.articleCalls.map(\.lastPathComponent), ["one", "two", "three"])
        XCTAssertEqual(after.state.state.enrichedLinkRecords.count, 3)
        XCTAssertTrue(after.state.state.pendingLinkJobs.isEmpty, "picked up once")
    }

    func testAnUpdateThatDoesNotComeLetsTheLinksGoOn() async throws {
        let app = app(), fetcher = FakeLinkFetcher()
        let service = links(app, fetcher)
        app.work.stopTakingWork()
        service.saveForRestart()
        service.noteFiled(noteURL: try link("one"), in: notes, echo: echo("one"))
        await service.awaitIdle()
        XCTAssertEqual(fetcher.totalCalls, 0)
        app.work.takeWorkAgain()
        service.resume()
        await service.awaitIdle()
        XCTAssertEqual(fetcher.totalCalls, 1, "once, though it was both in the list and on disk")
        XCTAssertTrue(app.state.state.pendingLinkJobs.isEmpty)
    }

    func testNothingIsFetchedAfterTheRestartWithLinksSwitchedOff() async throws {
        let before = app(), service = links(before, FakeLinkFetcher())
        before.work.stopTakingWork()
        service.saveForRestart()
        service.noteFiled(noteURL: try link("one"), in: notes, echo: echo("one"))
        let after = app()
        after.settings.update { $0.linkEnrichmentEnabled = false }
        let fetcher = FakeLinkFetcher(), next = links(after, fetcher)
        next.resume()
        await next.awaitIdle()
        XCTAssertEqual(fetcher.totalCalls, 0)
    }

    // MARK: - Transcripts

    func testATranscriptIsWorkInHandUntilItIsDoneAndNoNewOneStarts() async throws {
        let app = app(), launcher = FakeTranscriptSessionLauncher()
        let pipeline = root.appendingPathComponent("pipeline", isDirectory: true)
        try fm.createDirectory(at: pipeline, withIntermediateDirectories: true)
        app.settings.update { $0.transcriptPipelineFolder = pipeline.path }
        let service = TranscriptDispatchService(appState: app, ledger: TranscriptDispatchLedger(stateStore: app.state), launcher: launcher)
        for id in ["aaaaaaaaaaa", "bbbbbbbbbbb"] {
            _ = try link(id)
            service.captureEnriched(fingerprint: "yt:\(id)", url: "https://www.youtube.com/watch?v=\(id)", noteRelativePath: "Links/\(id).md")
        }
        await service.tick()
        XCTAssertEqual(launcher.launches.count, 1)
        XCTAssertEqual(app.work.counts, [.transcript: 1])

        app.work.stopTakingWork()
        await service.tick()
        XCTAssertFalse(app.work.isIdle, "still running")

        // Claude Code puts the transcript line into the note.
        let note = notes.appendingPathComponent("Links/aaaaaaaaaaa.md")
        let done = try String(contentsOf: note, encoding: .utf8) + "\nTranscript: [x](<Media/x.md>)\n"
        try done.write(to: note, atomically: true, encoding: .utf8)
        await service.tick()
        XCTAssertTrue(app.work.isIdle)
        await service.tick()
        XCTAssertEqual(launcher.launches.count, 1, "the second video waits for the restart")
        XCTAssertEqual(app.state.state.transcriptDispatchRecords.map(\.status), [.done, .pending])
    }

    func testATranscriptThatFailsIsAlsoOver() async throws {
        let app = app(), launcher = FakeTranscriptSessionLauncher()
        let pipeline = root.appendingPathComponent("pipeline", isDirectory: true)
        try fm.createDirectory(at: pipeline, withIntermediateDirectories: true)
        app.settings.update { $0.transcriptPipelineFolder = pipeline.path }
        let service = TranscriptDispatchService(appState: app, ledger: TranscriptDispatchLedger(stateStore: app.state), launcher: launcher)
        _ = try link("aaaaaaaaaaa")
        service.captureEnriched(fingerprint: "yt:aaaaaaaaaaa", url: "https://www.youtube.com/watch?v=aaaaaaaaaaa", noteRelativePath: "Links/aaaaaaaaaaa.md")
        await service.tick()
        XCTAssertFalse(app.work.isIdle)
        launcher.running = false
        await service.tick()
        XCTAssertTrue(app.work.isIdle)
    }

    // MARK: - Notes from the iPhone, files in the folder, waiting notes

    func testNotesFromTheIPhoneStayInICloudUntilAfterTheUpdate() async throws {
        let relay = root.appendingPathComponent("Relay", isDirectory: true)
        try fm.createDirectory(at: relay, withIntermediateDirectories: true)
        let candidates = try ["2026-12-25T10-00-00Z One", "2026-12-25T10-00-01Z Two"].map { name in
            let url = relay.appendingPathComponent(name + ".txt")
            try "words of \(name)".write(to: url, atomically: true, encoding: .utf8)
            return RelayCandidate(txtURL: url, audioURL: nil, relayFilename: url.lastPathComponent, baseName: name)
        }
        let app = app()
        let processor = RelayProcessor(
            appState: app, filer: RelayFiler(), ledger: RelayFiledLedger(stateStore: app.state), triageLedger: TriageLedger(stateStore: app.state))
        let batch = RelayScanBatch(candidates: candidates, orphanAudio: [])
        app.work.stopTakingWork()
        await processor.process(batch: batch)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: relay.path).count, 2)
        XCTAssertTrue(app.errors.isEmpty)
        app.work.takeWorkAgain()
        await processor.process(batch: batch)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: relay.path).count, 0)
        XCTAssertEqual(app.activity.recent.filter { $0.kind == .filed }.count, 2)
    }

    func testWaitingNotesStayOnThisMacUntilAfterTheUpdate() async throws {
        let app = app()
        let spool = SpoolStore(directory: root.appendingPathComponent("Spool"), stateStore: app.state)
        try await spool.add(text: "it waited", capturedAt: Date(), source: .raptureMac)
        let monitor = DestinationMonitor(
            appState: app, spool: spool, flusher: SpoolFlusher(), ledger: SpoolFiledLedger(stateStore: app.state),
            destinationGuard: DestinationGuard(directoryExists: { _ in true }, isVolumeRoot: { _ in true }))
        app.work.stopTakingWork()
        await monitor.tick()
        XCTAssertEqual(spool.count, 1)
        app.work.takeWorkAgain()
        await monitor.tick()
        XCTAssertEqual(spool.count, 0)
    }

    func testMovingTheNotesFolderIsWorkInHand() async {
        let app = app()
        try? "x".write(to: notes.appendingPathComponent("Links/a.md"), atomically: true, encoding: .utf8)
        var seen: [WorkInHand.Kind: Int] = [:]
        await app.setOutputFolder(root.appendingPathComponent("Moved"), consent: { _, _, _ in
            XCTAssertTrue(app.work.isIdle, "a question on screen is not work")
            Task { @MainActor in seen = app.work.counts }
            return .move
        })
        XCTAssertEqual(seen, [.folderMove: 1])
        XCTAssertTrue(app.work.isIdle)
    }

    // MARK: - A file iCloud never delivers

    func testAReadThatHangsIsGivenUp() async {
        do {
            _ = try await PatientRead.first(within: 0.05) { Thread.sleep(forTimeInterval: 1); return 1 }
            XCTFail("it had no answer in time")
        } catch {
            XCTAssertEqual(error.localizedDescription, "iCloud hasn't delivered it yet.")
        }
        let quick = try? await PatientRead.first(within: 5) { 2 }
        XCTAssertEqual(quick, 2)
    }

    /// The limit has to hold after any number of reads that never end. In the
    /// shared pool it stopped working after 63.
    func testTheLimitHoldsAfterManyReadsThatNeverEnd() async {
        let never = DispatchSemaphore(value: 0)
        let many = 150
        defer { for _ in 0..<many { never.signal() } }
        let givenUp = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<many {
                group.addTask {
                    do { _ = try await PatientRead.first(within: 0.2) { never.wait(); return 1 }; return false } catch { return true }
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        XCTAssertEqual(givenUp, many)
        let start = Date()
        let healthy = try? await PatientRead.first(within: 5) { 2 }
        XCTAssertEqual(healthy, 2, "a file that is there is still read")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testOneStuckFileBlocksOneThreadAndIsReadAgainOnceItIsFree() async {
        let never = DispatchSemaphore(value: 0)
        let started = Counter()
        for _ in 0..<3 {
            _ = try? await PatientRead.first(within: 0.05, key: "the file") { started.up(); never.wait(); return 1 }
        }
        XCTAssertEqual(started.value, 1, "the next tries do not add a thread each")
        never.signal()
        var read: Int?
        for _ in 0..<100 where read == nil {
            try? await Task.sleep(for: .milliseconds(10))
            read = try? await PatientRead.first(within: 5, key: "the file") { 2 }
        }
        XCTAssertEqual(read, 2)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        nonisolated init() {}
        nonisolated func up() { lock.withLock { count += 1 } }
        nonisolated var value: Int { lock.withLock { count } }
    }
}
