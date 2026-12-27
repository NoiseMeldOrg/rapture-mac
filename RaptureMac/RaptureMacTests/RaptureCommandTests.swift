import XCTest
@testable import Rapture

/// The `rapture` command on a notes folder made for the test.
final class RaptureCommandTests: XCTestCase {
    private var root: URL!
    private var folder: URL!
    /// 2026-12-27 09:00 in New York.
    private let now = ISO8601DateFormatter().date(from: "2026-12-27T14:00:00Z")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RaptureCommandTests-\(UUID().uuidString)", isDirectory: true)
        folder = root.appendingPathComponent("Rapture Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func command(running: Bool = true, input: String = "") -> RaptureCommand {
        RaptureCommand(
            folder: folder, supportDirectory: root, now: now, timeZone: TimeZone(identifier: "America/New_York")!,
            isAppRunning: { running }, relayFolder: root.appendingPathComponent("Relay"), readInput: { input }, version: "1.0.200")
    }

    private func write(_ path: String, _ text: String) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Notes as the app writes them.
    private func note(_ path: String, _ type: CaptureType, _ captured: String, _ body: String, link: String? = nil, raw: String? = nil, meeting: String? = nil) throws {
        try write(path, CaptureContract.compose(CaptureContract.Note(
            capturedAt: ISO8601DateFormatter().date(from: captured)!, source: .raptureIOS, type: type,
            rawMedia: link, body: body, rawBody: raw, meetingId: meeting)))
    }

    private func sample() throws {
        try note("Tasks/2026-12-26 Call the plumber.md", .task, "2026-12-26T20:00:00Z", "- [ ] Call the plumber about the kitchen", raw: "call the uh plumber")
        try note("Links/2026-12-26 A video about prices for web.md", .youtubeLink, "2026-12-27T02:13:29Z", """
            # A video about prices for web sites

            https://youtube.com/watch?v=abc

            Media:
            - [A video](<Media/2026-12-26 A video.md>)
            Transcript: [A video Transcript](<Media/2026-12-26 A video Transcript.md>)
            """, link: "https://youtube.com/watch?v=abc")
        try write("Links/Media/2026-12-26 A video Transcript.md", "He says that a Résumé site costs nine hundred dollars.")
        try note("Ideas/2026-12-01 An old idea.md", .idea, "2026-12-01T12:00:00Z", "A garden for the office")
        // Files that are not the app's.
        try write("Links/_Index of Links.md", "# Index")
        try write("Notes/My own.md", "---\ntags: x\n---\nmine")
    }

    private struct List: Decodable {
        struct Note: Decodable { let id, path, title, type: String; let says, text, match, url: String? }
        let folder: String, total: Int, notes: [Note]
    }

    private func list(_ arguments: String...) throws -> List {
        let reply = command().run(arguments + ["--json"])
        XCTAssertEqual(reply.code, 0, reply.error)
        return try JSONDecoder().decode(List.self, from: Data(reply.out.utf8))
    }

    // MARK: - Lists

    func testRecent_ShowsTheAppsNotesNewestFirst() throws {
        try sample()
        let list = try list("recent")
        XCTAssertEqual(list.folder, folder.path)
        XCTAssertEqual(list.notes.map(\.title), ["A video about prices for web sites", "Call the plumber"], "The whole title of a link, not the one cut for the file name")
        XCTAssertEqual(list.notes[0].text, "Links/Media/2026-12-26 A video Transcript.md")
        XCTAssertNil(list.notes[0].says)
        XCTAssertEqual(list.notes[1].says, "- [ ] Call the plumber about the kitchen", "The tidy words, not the raw ones")
        XCTAssertEqual(try self.list("recent", "--days", "60").total, 3)
        XCTAssertEqual(try self.list("recent", "--days", "60", "--type", "idea,task").notes.map(\.type), ["task", "idea"])
        XCTAssertEqual(try self.list("recent", "--type", "link").total, 1)
        XCTAssertEqual(try self.list("recent", "--type", "meeting").total, 0)
    }

    func testRecent_ReadsWellAsText() throws {
        try sample()
        let id = try XCTUnwrap(list("recent").notes.first?.id)
        XCTAssertNotNil(id.wholeMatch(of: #/[0-9a-f]{8}/#), id)
        let out = command().run(["recent", "--limit", "1"]).out
        XCTAssertEqual(out, """
            Notes folder: \(folder.path)
            2 notes in the last 7 days

            [\(id)]  2026-12-26 21:13  youtube-link  A video about prices for web sites
              Links/2026-12-26 A video about prices for web.md
              link: https://youtube.com/watch?v=abc
              text: Links/Media/2026-12-26 A video Transcript.md

            1 more. Show them with --limit 2.

            """)
    }

    // MARK: - Search

    func testFind_LooksInTitlesNotesAndTranscripts() throws {
        try sample()
        XCTAssertEqual(try list("find", "plumber").notes.map(\.title), ["Call the plumber"])
        let hit = try list("find", "resume", "costs").notes
        XCTAssertEqual(hit.map(\.type), ["youtube-link"], "Accents do not matter")
        XCTAssertEqual(hit.first?.match, "He says that a Résumé site costs nine hundred dollars.")
        XCTAssertEqual(try list("find", "garden").total, 1, "Search has no time limit of its own")
        XCTAssertEqual(try list("find", "garden", "--days", "7").total, 0)
        XCTAssertEqual(try list("find", "lumber").total, 0, "Only the starts of words")
        XCTAssertEqual(try list("find", "plumb").total, 1)
        XCTAssertEqual(try list("find", "plumber zebra giraffe").total, 0, "One word out of three is no match")
    }

    func testFind_ATitleComesFirst() throws {
        try note("Notes/2026-12-26 Something.md", .voiceNote, "2026-12-26T20:00:00Z", "a word about solar panels")
        try note("Notes/2026-12-02 Solar panels.md", .voiceNote, "2026-12-02T20:00:00Z", "for the roof")
        XCTAssertEqual(try list("find", "solar panels").notes.map(\.title), ["Solar panels", "Something"])
    }

    // MARK: - Done

    func testDone_TakesANoteOffTheNewList() throws {
        try sample()
        let path = "Tasks/2026-12-26 Call the plumber.md"
        XCTAssertEqual(try list("new").total, 2)
        let id = try XCTUnwrap(list("new", "--type", "task").notes.first?.id)
        XCTAssertEqual(command().run(["done", id]).out, "Done: 1\n")
        XCTAssertEqual(try list("new").notes.map(\.type), ["youtube-link"])
        XCTAssertEqual(try list("recent").total, 2)
        for name in [folder.appendingPathComponent(path).path, path, "./" + path, "tasks/2026-12-26 call the plumber.md", id.uppercased()] {
            XCTAssertEqual(command().run(["done", name]).out, "Done: 0 (1 already were)\n", "The same note under another name: \(name)")
        }
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("processed-log.md"), encoding: .utf8), path + "\n")
    }

    func testDone_KeepsAListThatOthersWrote() throws {
        try sample()
        try write("processed-log.md", "Links/2026-12-26 A video about prices for web.md")
        XCTAssertEqual(try list("new").notes.map(\.type), ["task"])
        _ = command().run(["done", "Tasks/2026-12-26 Call the plumber.md"])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("processed-log.md"), encoding: .utf8),
                       "Links/2026-12-26 A video about prices for web.md\nTasks/2026-12-26 Call the plumber.md\n")
        XCTAssertEqual(try list("new").total, 0)
    }

    /// A meeting gets a new name when its summary arrives.
    func testDone_AMeetingStaysDoneUnderItsNewName() throws {
        try note("Meetings/2026-12-26 Meeting.md", .meeting, "2026-12-26T20:00:00Z", "transcript", meeting: "M-1")
        _ = command().run(["done", "Meetings/2026-12-26 Meeting.md"])
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Meetings/2026-12-26 Meeting.md"))
        try note("Meetings/2026-12-26 Plans for spring.md", .meeting, "2026-12-26T20:00:00Z", "summary", meeting: "M-1")
        XCTAssertEqual(try list("recent").total, 1)
        XCTAssertEqual(try list("new").total, 0)
    }

    func testDone_RefusesWhatIsNoNote() throws {
        try sample()
        try Data("---\ntype: task\ncaptured: 2026-12-26T20:00:00Z\n---\n\nx".utf8).write(to: root.appendingPathComponent("outside.md"))
        for path in ["Tasks/none.md", "../outside.md", "/etc/hosts", "Notes/My own.md"] {
            let reply = command().run(["done", path])
            XCTAssertEqual(reply.code, 1, path)
            XCTAssertTrue(reply.error.contains(path), reply.error)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("processed-log.md").path))
    }

    // MARK: - Notes that strangers had a hand in

    /// A page can have any title and any text.
    func testAStrangersPage_CannotLeadOutOfTheFolderOrSteerTheTerminal() throws {
        try Data("hushword".utf8).write(to: root.appendingPathComponent("secret.txt"))
        try note("Links/2026-12-26 Odd.md", .articleLink, "2026-12-26T20:00:00Z",
                 "# Odd \u{1B}[31m $(touch x)\n\nMedia:\n- [x](<Media/../../../secret.txt>)\nTranscript: [x](<Media/../../../secret.txt>)", link: "https://example.com")
        try note("Notes/2026-12-26 Voice.md", .voiceNote, "2026-12-26T20:00:00Z", "see [x](<Media/a.md>)")
        let notes = try list("recent").notes
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes.allSatisfy { $0.text == nil })
        XCTAssertEqual(try list("find", "hushword").total, 0)
        XCTAssertFalse(command().run(["recent"]).out.contains("\u{1B}"))
    }

    func testAFolderThatMayNotBeRead_IsNotAnEmptyOne() throws {
        try sample()
        let tasks = folder.appendingPathComponent("Tasks").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: tasks)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tasks) }
        let reply = command().run(["new"])
        XCTAssertEqual(reply.code, 1)
        XCTAssertTrue(reply.error.contains("Privacy & Security"), reply.error)
    }

    /// 21:00 on the 25th in Los Angeles is the 26th in London, and the file
    /// carries the day in Los Angeles.
    func testRecent_AnEveningNoteFarWestIsNotSkipped() throws {
        try note("Notes/2026-12-25 Late.md", .voiceNote, "2026-12-26T05:00:00Z", "late")
        var west = command()
        west.now = ISO8601DateFormatter().date(from: "2026-12-27T04:00:00Z")!
        XCTAssertTrue(west.run(["recent", "--days", "1"]).out.contains("Late"))
    }

    // MARK: - Add

    /// The app's own inbox reader must take what the command puts there.
    func testAdd_PutsANoteWhereTheAppPicksItUp() throws {
        XCTAssertEqual(command().run(["add", "Call", "the", "plumber", "--on", "Monday"]).out, "Saved. Rapture files it in a few seconds.\n")
        XCTAssertTrue(command(running: false, input: "Line one\nLine two\n").run(["add", "-"]).out.contains("not running"))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(names, ["2026-12-27T14-00-00Z-1.txt", "2026-12-27T14-00-00Z.txt"], "Two in one second both stay")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(names[1]), encoding: .utf8), "Call the plumber --on Monday")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(names[0]), encoding: .utf8), "Line one\nLine two")
        for name in names {
            let info = CaptureContract.parseSourceFilename(name)
            XCTAssertEqual(info.capturedAt, now, name)
            XCTAssertNil(info.relayTitle, name)
        }
        XCTAssertEqual(command().run(["add", "  "]).code, 2)
        try JSONEncoder().encode(Settings(paused: true)).write(to: root.appendingPathComponent("settings.json"))
        XCTAssertTrue(command().run(["add", "x"]).out.contains("paused"))
    }

    // MARK: - Status and mistakes

    func testStatus_SaysWhatIsWrong() throws {
        var state = PersistedState(lastCaptureAt: now)
        state.errorRecords = [ErrorRecord(source: .folder, message: "The drive is full", at: now)]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: root.appendingPathComponent("state.json"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Relay"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("Relay/2026-12-27T13-00-00Z A.txt"))
        XCTAssertEqual(command().run(["status"]).out, """
            Rapture is running
            Notes folder: \(folder.path)
            Last note saved: 2026-12-27T14:00:00Z
            On the way from the iPhone: 1
            Problem: The drive is full

            """)
        XCTAssertTrue(command(running: false).run(["status"]).out.hasPrefix("Rapture is not running"))
    }

    func testMistakes_AreExplained() throws {
        for (arguments, words) in [
            (["dance"], "There is no \"dance\""), (["recent", "--days"], "--days needs a number"), (["recent", "--days", "0"], "--days needs a number"),
            (["recent", "--type", "poem"], "no type \"poem\""), (["recent", "--type"], "--type needs a type"), (["recent", "--loud"], "no option --loud"),
            (["find"], "Say what to look for"), (["recent", "plumber"], "rapture find plumber"), (["done"], "Say which note"),
        ] {
            let reply = command().run(arguments)
            XCTAssertEqual(reply.code, 2, "\(arguments)")
            XCTAssertTrue(reply.error.contains(words), reply.error)
            XCTAssertEqual(reply.out, "")
        }
        XCTAssertTrue(command().run([]).out.contains("rapture new"))
        try FileManager.default.removeItem(at: folder)
        let gone = command().run(["new"])
        XCTAssertEqual(gone.code, 1)
        XCTAssertTrue(gone.error.contains("connect the drive"), gone.error)
        XCTAssertEqual(command().run(["add", "x"]).code, 1, "A note must not make a folder on a drive that is away")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testNotesFolder_Order() throws {
        func path(_ environment: [String: String]) -> String { RaptureCommand.notesFolder(environment: environment, supportDirectory: root).path }
        XCTAssertEqual(path([:]), AppSupportDirectory.defaultOutputFolder.path)
        try Data("/tmp/some where\n".utf8).write(to: root.appendingPathComponent("output-folder.path"))
        XCTAssertEqual(path([:]), "/tmp/some where")
        XCTAssertEqual(path(["RAPTURE_NOTES_FOLDER": "/tmp/else"]), "/tmp/else")
    }

    // MARK: - The skill and its installer, from inside this app

    /// Every command that the skill and the help name must exist.
    func testSkill_NamesOnlyRealCommands() throws {
        let skill = try String(contentsOf: Bundle.main.examplesURL.appendingPathComponent("claude-code/skill/rapture/SKILL.md"), encoding: .utf8)
        try sample()
        for text in [skill, RaptureCommand.help] {
            let verbs = Set(text.matches(of: #/(?:`|\n  )rapture ([a-z]+)/#).map { String($0.1) })
            XCTAssertTrue(verbs.isSuperset(of: ["new", "recent", "find", "done", "add", "status"]), "\(verbs)")
            for verb in verbs {
                XCTAssertFalse(command().run([verb]).error.contains("There is no"), verb)
            }
        }
    }

    private func script(_ name: String, home: URL) throws -> (code: Int32, output: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [Bundle.main.scriptsURL.appendingPathComponent(name).path]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testInstaller_LinksTheSkillAndTheCommand_AndTakesThemAway() throws {
        let fm = FileManager.default, home = root.appendingPathComponent("home")
        try fm.createDirectory(at: home.appendingPathComponent(".agents/skills"), withIntermediateDirectories: true)
        let skill = home.appendingPathComponent(".claude/skills/rapture"), command = home.appendingPathComponent(".local/bin/rapture")

        for _ in 1...2 { // a second install changes nothing
            let result = try script("install-claude-skill.sh", home: home)
            XCTAssertEqual(result.code, 0, result.output)
        }
        XCTAssertTrue(fm.fileExists(atPath: skill.appendingPathComponent("SKILL.md").path))
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent(".agents/skills/rapture/SKILL.md").path))
        XCTAssertTrue(fm.isExecutableFile(atPath: command.path))
        XCTAssertEqual(StatusParser.parse(try script("status.sh", home: home).output).skill, .init(linked: true, command: true))

        XCTAssertEqual(try script("uninstall-claude-skill.sh", home: home).code, 0)
        XCTAssertFalse(fm.fileExists(atPath: skill.path))
        XCTAssertFalse(fm.fileExists(atPath: command.path))
        XCTAssertEqual(StatusParser.parse(try script("status.sh", home: home).output).skill, .init())
        XCTAssertTrue(try script("uninstall-claude-skill.sh", home: home).output.contains("nothing to remove"))
        XCTAssertTrue(fm.fileExists(atPath: Bundle.main.examplesURL.appendingPathComponent("claude-code/skill/rapture/SKILL.md").path), "Only the links go")
    }

    func testInstaller_NeverReplacesWhatIsTheUsers() throws {
        let fm = FileManager.default, home = root.appendingPathComponent("home")
        let skill = home.appendingPathComponent(".claude/skills/rapture"), command = home.appendingPathComponent(".local/bin/rapture")
        try fm.createDirectory(at: skill, withIntermediateDirectories: true)
        try fm.createDirectory(at: command.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: skill.appendingPathComponent("SKILL.md"))
        try Data("mine".utf8).write(to: command)

        let refused = try script("install-claude-skill.sh", home: home)
        XCTAssertNotEqual(refused.code, 0)
        XCTAssertTrue(refused.output.contains("skill of your own"), refused.output)

        try fm.moveItem(at: skill, to: home.appendingPathComponent(".claude/skills/my-rapture"))
        XCTAssertEqual(try script("install-claude-skill.sh", home: home).code, 0)
        XCTAssertEqual(try script("uninstall-claude-skill.sh", home: home).code, 0)
        XCTAssertEqual(try String(contentsOf: command, encoding: .utf8), "mine")
    }
}
