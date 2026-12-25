import XCTest
@testable import Rapture

/// Replies go out in a line of their own. The first one asks the person
/// something, and nobody may be at the Mac to answer: no note waits for that.
@MainActor
final class ReplyLineTests: XCTestCase {

    private var root: URL!
    private var app: AppState!
    private var echo: EchoGuard!
    private let messages = Messages()
    private let person = Person()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("replies-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Notes"), withIntermediateDirectories: true)
        app = AppState(supportDirectory: root.appendingPathComponent("Support"))
        app.settings.update { $0.outputFolder = root.appendingPathComponent("Notes"); $0.replyMode = .all }
        app.permissionState = .ok
        echo = EchoGuard(stateStore: app.state)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: - Stand-ins

    private final class Messages: AppleScriptSending, NotificationDispatching, @unchecked Sendable {
        var sent: [String] = [], notified: [String] = []
        var isBlocked = false
        var whileSending: (@MainActor (String) -> Void)?
        func send(text: String, toChatGuid _: String) async throws {
            await whileSending?(text)
            if isBlocked { throw AppleScriptSendError(exitCode: 1, stderr: "Not authorized to send Apple events to Messages. (-1743)") }
            sent.append(text)
        }
        func send(title _: String, body: String) async { notified.append(body) }
    }

    /// Someone who is not at the Mac until `clicks` is called.
    private final class Person {
        private(set) var questions = 0
        private var waiting: CheckedContinuation<Bool?, Never>?
        func isAsked() async -> Bool? {
            questions += 1
            return await withCheckedContinuation { waiting = $0 }
        }
        func clicks(_ yes: Bool?) { waiting?.resume(returning: yes); waiting = nil }
    }

    private struct Writer: FileWriting {
        let folder: URL
        func write(_ captured: CapturedMessage, to _: URL, mode _: TriageMode) async -> WriteResult {
            WriteResult(outcome: .success(folder.appendingPathComponent("\(captured.event.rowid).md")), failedAttachments: [])
        }
    }

    private func texts() -> BatchProcessor {
        let person = self.person
        return BatchProcessor(
            appState: app, writer: Writer(folder: root.appendingPathComponent("Notes")),
            replier: Replier(
                sender: messages, echoGuard: echo, notifications: messages, stateStore: app.state, appState: app,
                prePromptHandler: { await person.isAsked() }, deniedHandler: { _ = await person.isAsked() }),
            echoGuard: echo, contentDedupCache: ContentDedupCache(stateStore: app.state),
            spool: SpoolStore(directory: root.appendingPathComponent("Spool"), stateStore: app.state),
            destinationGuard: DestinationGuard(directoryExists: { _ in true }, isVolumeRoot: { _ in true }),
            selfHandlesProvider: { ["me@example.com"] }, selfChatGuidProvider: { "iMessage;-;me@example.com" }, advanceWatermark: { _ in })
    }

    private func text(_ row: Int64) -> MessageEvent {
        MessageEvent(
            rowid: row, guid: "g\(row)", text: "note number \(row)", attributedBody: nil, dateAppleNs: row * 1_000_000_000,
            isFromMe: false, cacheHasAttachments: false, service: "iMessage",
            handleId: "me@example.com", chatGuid: "iMessage;-;me@example.com", chatStyle: 45, attachments: [])
    }

    private func settle() async { for _ in 0..<40 { await Task.yield() } }

    // MARK: - "Should Rapture text you back?"

    func testNotesGoOnWhileTheQuestionIsOnScreen() async {
        let processor = texts()
        await processor.process(batch: [text(1)])
        await settle()
        XCTAssertEqual(person.questions, 1)
        XCTAssertTrue(app.work.isIdle, "a question is not work: an update need not wait for it")

        let second = await processor.process(batch: [text(2)])
        XCTAssertEqual(second.successCount, 1, "saved, with nobody at the Mac")
        var isFree = false
        await app.captureGate.withLock { isFree = true }
        XCTAssertTrue(isFree, "and the iPhone app's notes too")
        XCTAssertEqual(messages.sent, [])

        person.clicks(true)
        await processor.repliesDone()
        XCTAssertEqual(messages.sent, ["✅ Saved", "✅ Saved"])
        XCTAssertEqual(person.questions, 1, "asked once")
        XCTAssertTrue(app.work.isIdle)
    }

    func testManyNotesSavedMeanwhileGetOneSummary() async {
        let processor = texts()
        await processor.process(batch: [text(1)])
        await settle()
        for row in 2...13 { await processor.process(batch: [text(Int64(row))]) }
        person.clicks(true)
        await processor.repliesDone()
        XCTAssertEqual(messages.sent, ["✅ Saved", "📥 Caught up: 12 notes"], "not thirteen texts at once")
    }

    func testAfterNoRepliesNothingIsSent() async {
        let processor = texts()
        for row in 1...13 { await processor.process(batch: [text(Int64(row))]) }
        await settle()
        app.settings.update { $0.replyMode = .off } // what the button does
        person.clicks(false)
        await processor.repliesDone()
        XCTAssertEqual(messages.sent, [])
        XCTAssertEqual(messages.notified, [])
        XCTAssertEqual(app.automationPermissionState, .unknown, "a choice, not a problem")
    }

    /// Quitting closes an open question without a click. That is not a yes.
    func testAQuestionThatGoesAwayWithoutAClickSendsNothing() async {
        let processor = texts()
        await processor.process(batch: [text(1)])
        await settle()
        person.clicks(nil)
        await processor.repliesDone()
        XCTAssertEqual(messages.sent, [])
        XCTAssertFalse(app.state.state.automationPrePromptShown)
        XCTAssertEqual(app.settings.settings.replyMode, .all, "nobody said no either")

        await processor.process(batch: [text(2)])
        await settle()
        XCTAssertEqual(person.questions, 2, "asked again with the next note")
        person.clicks(true)
        await processor.repliesDone()
        XCTAssertEqual(messages.sent, ["✅ Saved"])
    }

    func testTheQuestionDoesNotComeWhileAnUpdateWaits() async {
        let processor = texts()
        let running = Task { await app.work.during(.notes) { await processor.process(batch: [text(1)]) } }
        app.work.stopTakingWork()
        _ = await running.value
        app.work.takeWorkAgain()
        await processor.process(batch: [text(1)])
        app.work.stopTakingWork()
        await processor.repliesDone()
        XCTAssertEqual(person.questions, 0)
        XCTAssertFalse(app.state.state.automationPrePromptShown, "it comes with the next note")
        XCTAssertTrue(app.work.isIdle)
    }

    // MARK: - "Your Mac is blocking Rapture's replies"

    func testNotesGoOnWhileThatIsOnScreen() async {
        app.state.update { $0.automationPrePromptShown = true }
        messages.isBlocked = true
        let processor = texts()
        await processor.process(batch: [text(1)])
        await settle()
        XCTAssertEqual(person.questions, 1)
        XCTAssertEqual(app.automationPermissionState, .required, "the menu says it at once")
        XCTAssertTrue(app.work.isIdle)
        let second = await processor.process(batch: [text(2)])
        XCTAssertEqual(second.successCount, 1)
        person.clicks(true)
        await processor.repliesDone()
        XCTAssertEqual(person.questions, 1, "said once, not for every note")
    }

    func testThatDoesNotComeWhileAnUpdateWaits() async {
        app.state.update { $0.automationPrePromptShown = true }
        messages.isBlocked = true
        messages.whileSending = { [app] _ in app!.work.stopTakingWork() }
        let processor = texts()
        await processor.process(batch: [text(1)])
        await processor.repliesDone()
        XCTAssertEqual(person.questions, 0, "it would keep the app from restarting")
        XCTAssertEqual(app.automationPermissionState, .required, "the menu still says it")
        XCTAssertTrue(app.work.isIdle)
    }

    // MARK: - Its own reply

    /// Texts are now read while a reply is on its way. Rapture must know its
    /// own words by then, or a reply becomes a note, which gets a reply.
    func testAReplyThatComesBackWhileItIsBeingSentIsNotANote() async {
        app.state.update { $0.automationPrePromptShown = true }
        var recognized: [Bool] = []
        messages.whileSending = { [echo] in recognized.append(echo!.consume(chatGuid: "iMessage;-;me@example.com", text: $0)) }
        let processor = texts()
        await processor.process(batch: [text(1)])
        await processor.repliesDone()
        XCTAssertEqual(recognized, [true])
        XCTAssertTrue(echo.consume(chatGuid: "iMessage;-;me@example.com", text: "✅ Saved"), "and still afterwards")
    }

    func testAReplyOnItsWayIsWorkInHand() async {
        app.state.update { $0.automationPrePromptShown = true }
        var counts: [WorkInHand.Kind: Int] = [:]
        messages.whileSending = { [app] _ in counts = app!.work.counts }
        let processor = texts()
        await app.work.during(.notes) { await processor.process(batch: [text(1)]) }
        XCTAssertFalse(app.work.isIdle, "no gap between the note and its reply")
        await processor.repliesDone()
        XCTAssertEqual(counts, [.notes: 1])
        XCTAssertTrue(app.work.isIdle)
    }
}
