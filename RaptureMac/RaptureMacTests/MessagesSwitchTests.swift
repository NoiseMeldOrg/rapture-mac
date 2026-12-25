import SQLite3
import XCTest
@testable import Rapture

/// Settings → Phone → "Texts I send myself", switched while the app runs: off
/// reads nothing, on again saves what was sent in between, and no text is ever
/// saved twice. Runs the real pipeline on a small database of its own.
@MainActor
final class MessagesSwitchTests: XCTestCase {

    private var root: URL!
    private var db: OpaquePointer?
    private var nextRow = 1

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("messages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Stays open for the whole test, as Messages keeps its own open.
        XCTAssertEqual(sqlite3_open(root.appendingPathComponent("chat.db").path, &db), SQLITE_OK)
        run("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE message(ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, date INTEGER,
            is_from_me INTEGER, cache_has_attachments INTEGER, service TEXT, handle_id INTEGER, account TEXT);
        CREATE TABLE chat(ROWID INTEGER PRIMARY KEY, guid TEXT, style INTEGER);
        CREATE TABLE chat_message_join(chat_id INTEGER, message_id INTEGER);
        CREATE TABLE handle(ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE chat_handle_join(chat_id INTEGER, handle_id INTEGER);
        CREATE TABLE attachment(ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT, transfer_name TEXT);
        CREATE TABLE message_attachment_join(message_id INTEGER, attachment_id INTEGER);
        INSERT INTO handle VALUES(1, '+15555550123');
        INSERT INTO chat VALUES(1, 'iMessage;-;+15555550123', 45);
        INSERT INTO chat_handle_join VALUES(1, 1);
        """)
        send("an old text", fromMe: true)
    }

    override func tearDownWithError() throws {
        sqlite3_close(db)
        try? FileManager.default.removeItem(at: root)
    }

    private func run(_ sql: String) {
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }

    private func send(_ text: String, fromMe: Bool = false) {
        let now = Int(Date().timeIntervalSinceReferenceDate * 1_000_000_000)
        run("""
        INSERT INTO message VALUES(\(nextRow), 'guid-\(nextRow)', '\(text)', NULL, \(now), \(fromMe ? 1 : 0), 0, 'iMessage', 1, 'p:+15555550123');
        INSERT INTO chat_message_join VALUES(1, \(nextRow));
        """)
        nextRow += 1
    }

    private func savedNotes(_ app: AppState) -> [String] {
        app.activity.recent.filter { $0.kind == .filed }.map { NoteWords.title(of: $0.summary) }.reversed()
    }

    private func wait(_ seconds: TimeInterval = 8, until condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try await Task.sleep(for: .milliseconds(50)) }
    }

    func testOffReadsNothingAndOnAgainLosesAndRepeatsNothing() async throws {
        let app = AppState(supportDirectory: root.appendingPathComponent("support"))
        app.settings.update {
            $0.outputFolder = root.appendingPathComponent("Notes Folder", isDirectory: true)
            $0.replyMode = .off // nothing may reach the real Messages app
        }
        let pipeline = Pipeline(appState: app, messagesDatabase: root.appendingPathComponent("chat.db"))
        await pipeline.startMessagesForTests()
        defer { pipeline.stop() }
        XCTAssertEqual(app.permissionState, .ok)

        send("one")
        try await wait { savedNotes(app).count == 1 }
        XCTAssertEqual(savedNotes(app), ["One"])

        app.automationPermissionState = .required
        app.recordError(ProblemWords.repliesBlocked, source: .reply)
        app.settings.update { $0.readMessages = false }
        await pipeline.applyMessagesSetting()
        XCTAssertEqual(app.permissionState, .notNeeded)
        XCTAssertEqual(app.automationPermissionState, .unknown, "no replies, nothing to allow")
        XCTAssertTrue(app.errors.isEmpty)
        send("two")
        try await Task.sleep(for: .milliseconds(2_500))
        XCTAssertEqual(savedNotes(app), ["One"], "off reads nothing")

        app.settings.update { $0.readMessages = true }
        await pipeline.applyMessagesSetting()
        try await wait { savedNotes(app).count == 2 }
        XCTAssertEqual(savedNotes(app), ["One", "Two"])

        // Off and on as fast as a person can click, without waiting for either.
        for on in [false, true, false, true] {
            Task {
                app.settings.update { $0.readMessages = on }
                await pipeline.applyMessagesSetting()
            }
        }
        send("three")
        try await wait { savedNotes(app).count == 3 }
        try await Task.sleep(for: .milliseconds(2_500))
        XCTAssertEqual(savedNotes(app), ["One", "Two", "Three"], "one watcher, one copy")
        XCTAssertEqual(app.permissionState, .ok)
    }

    func testAMissingDatabaseIsNotedAndThenPickedUpWithoutARestart() async throws {
        let app = AppState(supportDirectory: root.appendingPathComponent("support"))
        app.settings.update { $0.replyMode = .off }
        app.recordError("left from before", source: .messagesDatabase)
        let later = root.appendingPathComponent("later.db")
        let pipeline = Pipeline(appState: app, messagesDatabase: later)
        await pipeline.startMessagesForTests()
        defer { pipeline.stop() }
        XCTAssertEqual(app.permissionState, .fullDiskAccessRequired)

        try FileManager.default.createSymbolicLink(at: later, withDestinationURL: root.appendingPathComponent("chat.db"))
        for end in ["-wal", "-shm"] {
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("later.db" + end), withDestinationURL: root.appendingPathComponent("chat.db" + end))
        }
        try await wait { app.permissionState == .ok }
        XCTAssertEqual(app.permissionState, .ok, "setup sees by itself that it is done")
        XCTAssertTrue(app.errors.isEmpty, "an old error doesn't outlive the fix")
    }
}
