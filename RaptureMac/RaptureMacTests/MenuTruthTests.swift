import XCTest
@testable import Rapture

/// The menu may never say that notes are being saved while one is not. Each
/// test is a state in which it once did (review of the setup release).
@MainActor
final class MenuTruthTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("truth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Notes"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// Someone whose notes have been arriving.
    private func workingApp(readMessages: Bool = true) -> AppState {
        let app = AppState(supportDirectory: root.appendingPathComponent("Support"))
        app.settings.update {
            $0.outputFolder = root.appendingPathComponent("Notes")
            $0.readMessages = readMessages
            $0.replyMode = .off
        }
        app.state.update {
            $0.setup = nil
            $0.destinationChoicePending = false
            $0.lastCaptureAt = Date()
            $0.relayFiledRecords = [RelayFiledEntry(relayFilename: "2026-12-20T10-00-00Z Garden.txt", filedAt: Date().addingTimeInterval(-86_400))]
        }
        app.permissionState = readMessages ? .ok : .notNeeded
        app.relayStatus = .watching
        XCTAssertTrue(app.statusLine.primary.hasPrefix("Working."), "the starting point")
        return app
    }

    private func assertNotWorking(_ app: AppState, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
        let status = app.statusLine
        XCTAssertFalse(status.primary.contains("being saved"), "\(why): \(status.primary)", file: file, line: line)
        XCTAssertNotEqual(status.kind, .capturing, why, file: file, line: line)
        XCTAssertFalse((status.detail ?? "").isEmpty, "\(why): say what to do", file: file, line: line)
    }

    // MARK: - Notes from the iPhone app

    func testANoteStuckInICloud() {
        let app = workingApp()
        app.relayStatus = .waitingForDownload(count: 1)
        app.relayWaitingSince = Date().addingTimeInterval(-60)
        XCTAssertEqual(app.statusLine.kind, .capturing, "a minute is normal")
        app.relayWaitingSince = Date().addingTimeInterval(-15 * 60)
        assertNotWorking(app, "stuck for 15 minutes")
    }

    func testAnIPhoneOnlyUserWhoseICloudFolderIsGone() {
        let app = workingApp(readMessages: false)
        app.relayStatus = .waitingForFolder
        assertNotWorking(app, "nothing can arrive any more")
    }

    // MARK: - Before an update

    func testDuringTheWaitForAnUpdateNewNotesWait() {
        let app = workingApp()
        app.work.stopTakingWork()
        XCTAssertEqual(app.statusLine.primary, "Rapture is about to update.")
        XCTAssertEqual(app.statusLine.detail, "New notes wait and are saved right after.")
        XCTAssertNotEqual(app.statusLine.kind, .capturing, "no green check")
        app.recordError("The disk is full", source: .capture)
        XCTAssertEqual(app.statusLine.kind, .error, "a problem still comes first")
        app.clearError(source: .capture)
        app.work.takeWorkAgain()
        XCTAssertEqual(app.statusLine.kind, .capturing)
    }

    // MARK: - A note that keeps failing

    private final class Writer: FileWriting, @unchecked Sendable {
        var failing: Set<Int64> = []
        let folder: URL
        init(_ folder: URL) { self.folder = folder }
        func write(_ captured: CapturedMessage, to _: URL, mode _: TriageMode) async -> WriteResult {
            failing.contains(captured.event.rowid)
                ? WriteResult(outcome: .failure(reason: "The disk is full"), failedAttachments: [])
                : WriteResult(outcome: .success(folder.appendingPathComponent("note-\(captured.event.rowid).md")), failedAttachments: [])
        }
    }
    private final class Clock: @unchecked Sendable { var now = Date() }
    private final class NoSender: AppleScriptSending, @unchecked Sendable {
        func send(text _: String, toChatGuid _: String) async throws {}
    }
    private final class NoNotifications: NotificationDispatching, @unchecked Sendable {
        func send(title _: String, body _: String) async {}
    }

    private func processor(_ app: AppState, _ writer: Writer, _ clock: Clock) -> BatchProcessor {
        let echo = EchoGuard(stateStore: app.state)
        return BatchProcessor(
            appState: app, writer: writer,
            replier: Replier(sender: NoSender(), echoGuard: echo, notifications: NoNotifications(), stateStore: app.state, appState: app, prePromptHandler: { true }),
            echoGuard: echo, contentDedupCache: ContentDedupCache(stateStore: app.state),
            spool: SpoolStore(directory: root.appendingPathComponent("Spool"), stateStore: app.state),
            destinationGuard: DestinationGuard(directoryExists: { _ in true }, isVolumeRoot: { _ in true }),
            selfHandlesProvider: { ["me@example.com"] }, selfChatGuidProvider: { nil },
            advanceWatermark: { row in app.state.update { $0.chatDbWatermark = max($0.chatDbWatermark, row) } },
            clock: { clock.now })
    }

    private func text(_ row: Int64, _ words: String) -> MessageEvent {
        MessageEvent(
            rowid: row, guid: "g\(row)", text: words, attributedBody: nil, dateAppleNs: row * 1_000_000_000,
            isFromMe: false, cacheHasAttachments: false, service: "iMessage",
            handleId: "me@example.com", chatGuid: "iMessage;-;me@example.com", chatStyle: 45, attachments: [])
    }

    func testDismissedWhileTheNoteStillFails() async {
        let app = workingApp(), writer = Writer(root), clock = Clock()
        writer.failing = [5]
        let processor = processor(app, writer, clock)
        let batch = [text(5, "rent is due")]
        _ = await processor.process(batch: batch)
        assertNotWorking(app, "it failed")

        app.dismissAllErrors()
        clock.now += BatchProcessor.failureRetryBackoff
        _ = await processor.process(batch: batch)
        assertNotWorking(app, "dismissed, and it failed again")

        writer.failing = []
        clock.now += BatchProcessor.failureRetryBackoff
        _ = await processor.process(batch: batch)
        XCTAssertEqual(app.statusLine.kind, .capturing, "saved at last")
    }

    func testAnotherNoteSavedWhileOneStillFails() async {
        let app = workingApp(), writer = Writer(root), clock = Clock()
        writer.failing = [5]
        let processor = processor(app, writer, clock)
        _ = await processor.process(batch: [text(5, "first"), text(6, "second")])
        assertNotWorking(app, "the first note is still not saved")
        clock.now += 1
        _ = await processor.process(batch: [text(5, "first"), text(6, "second"), text(7, "third")])
        assertNotWorking(app, "a later one saved too")
    }

    func testAFailingNoteThatWasDeletedInMessagesIsForgotten() async {
        let app = workingApp(), writer = Writer(root), clock = Clock()
        writer.failing = [5]
        let processor = processor(app, writer, clock)
        _ = await processor.process(batch: [text(5, "first")])
        clock.now += BatchProcessor.failureRetryBackoff
        _ = await processor.process(batch: [text(6, "second")])
        XCTAssertEqual(app.statusLine.kind, .capturing, "nothing is failing any more")
    }

    func testANoteRaptureStoppedTryingToSaveStaysOnShow() async {
        let app = workingApp(), writer = Writer(root), clock = Clock()
        writer.failing = [5]
        let processor = processor(app, writer, clock)
        _ = await processor.process(batch: [text(5, "first")])
        clock.now += BatchProcessor.giveUpAfter + 1
        _ = await processor.process(batch: [text(5, "first"), text(6, "second")])
        assertNotWorking(app, "its words are only in a file")
        app.dismissAllErrors()
        XCTAssertEqual(app.statusLine.kind, .capturing, "seen and dismissed")
    }
}
