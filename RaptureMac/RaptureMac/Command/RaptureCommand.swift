import AppKit
import Foundation

/// The `rapture` command: the notes folder for AI assistants and scripts.
///
/// It is the app's own program, started with `cli` as its first word (see
/// `EntryPoint`), so it always knows the same folders and the same note format
/// as the app that wrote them, and an app update updates it too. It opens no
/// window and no network connection, and it only ever writes two things: the
/// list of handled notes, and a new note in the inbox.
nonisolated struct RaptureCommand {
    var folder: URL
    /// Where `state.json` and `settings.json` are.
    var supportDirectory: URL?
    var now = Date()
    var timeZone = TimeZone.current
    var cloud = CloudFiles.live
    var isAppRunning: () -> Bool = { false }
    var relayFolder: URL?
    var readInput: () -> String = { "" }
    var version = ""

    struct Reply: Equatable {
        var out = ""
        var error = ""
        var code: Int32 = 0
    }

    static let help = """
    rapture: the notes that Rapture for Mac has saved on this Mac.

      rapture new [--days 7]        Notes that nobody has marked as done yet, newest first
      rapture recent [--days 7]     All notes of the last days, done or not
      rapture find <words>          Search titles, notes, transcripts and saved articles
      rapture done <id> ...         Mark notes as done, so "new" stops listing them
      rapture add <text>            Save a new note (use - to read it from standard input)
      rapture status                Is Rapture running, where the notes are, what is waiting

    Options for new, recent and find:
      --days <n>      How far back to look (find looks at everything unless you say so)
      --type <list>   note, task, idea, journal, link, meeting (more than one: task,idea)
      --limit <n>     How many to show (30)
      --json          Machine-readable output, also for status

    The id stands in brackets, like [3fa9c1d2]. Never put a title or a path in a shell command: titles
    come from web pages and can hold characters that a shell runs.
    Paths are inside the notes folder, which is the first line of every list.
    "text:" is the saved transcript or article of a link: read that file, do not fetch the link again.

    """

    // MARK: - Running

    /// Runs the command for this Mac and this app.
    @MainActor
    static func main(_ arguments: [String]) -> Int32 {
        let support = try? AppSupportDirectory.url()
        let command = RaptureCommand(
            folder: notesFolder(environment: ProcessInfo.processInfo.environment, supportDirectory: support),
            supportDirectory: support,
            isAppRunning: {
                NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "noisemeld.RaptureMac")
                    .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            },
            relayFolder: RelayWatcher.defaultRelayFolder,
            readInput: { String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) },
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
        let reply = command.run(arguments)
        FileHandle.standardOutput.write(Data(reply.out.utf8))
        FileHandle.standardError.write(Data(reply.error.utf8))
        return reply.code
    }

    static func notesFolder(environment: [String: String], supportDirectory: URL?) -> URL {
        if let path = environment["RAPTURE_NOTES_FOLDER"], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let sidecar = supportDirectory?.appendingPathComponent(OutputFolderSidecar.fileName),
           let path = try? String(contentsOf: sidecar, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return AppSupportDirectory.defaultOutputFolder
    }

    func run(_ arguments: [String]) -> Reply {
        guard let verb = arguments.first, !["help", "--help", "-h"].contains(verb) else { return Reply(out: Self.help) }
        do {
            var options = Options()
            // Text to save is the user's: a "--" in it is no option.
            if verb == "add" { return try add(Array(arguments.dropFirst())) }
            options = try Options(Array(arguments.dropFirst()))
            switch verb {
            case "new", "recent": return try list(onlyNew: verb == "new", options)
            case "find": return try find(options)
            case "done": return try done(options)
            case "status": return try status(options)
            case "version", "--version": return Reply(out: "rapture \(version)\n")
            default: throw Problem("There is no \"\(verb)\". Run: rapture help", code: 2)
            }
        } catch let problem as Problem {
            return Reply(error: "rapture: \(problem.text)\n", code: problem.code)
        } catch CocoaError.fileReadNoPermission, CocoaError.fileWriteNoPermission {
            return Reply(error: "rapture: macOS does not let this program use \(folder.path). Allow your terminal app or assistant in System Settings > Privacy & Security > Files and Folders.\n", code: 1)
        } catch {
            return Reply(error: "rapture: \(error.localizedDescription)\n", code: 1)
        }
    }

    struct Problem: Error {
        let text: String
        let code: Int32
        init(_ text: String, code: Int32 = 1) { self.text = text; self.code = code }
    }

    struct Options {
        var words: [String] = []
        var days: Int?
        var types: Set<String> = []
        var limit = 30
        var json = false

        init() {}

        init(_ arguments: [String]) throws {
            var rest = arguments[...]
            func number(_ name: String) throws -> Int {
                guard let value = rest.popFirst().flatMap(Int.init), value > 0 else { throw Problem("\(name) needs a number, like \(name) 7", code: 2) }
                return value
            }
            while let word = rest.popFirst() {
                switch word {
                case "--json": json = true
                case "--days": days = min(try number(word), 36_500)
                case "--limit": limit = try number(word)
                case "--type":
                    for name in (rest.popFirst() ?? "").split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) {
                        switch name {
                        case "note", "notes": types.insert("voice-note")
                        case "link", "links": types.formUnion(["youtube-link", "article-link"])
                        default:
                            let one = ["tasks": "task", "ideas": "idea", "meetings": "meeting"][name] ?? name
                            guard CaptureType(rawValue: one) != nil else {
                                throw Problem("There is no type \"\(name)\". Types: note, task, idea, journal, link, meeting", code: 2)
                            }
                            types.insert(one)
                        }
                    }
                    guard !types.isEmpty else { throw Problem("--type needs a type, like --type task", code: 2) }
                case "--": words += rest; rest = []
                case let word where word.hasPrefix("--"): throw Problem("There is no option \(word). Run: rapture help", code: 2)
                default: words.append(word)
                }
            }
        }
    }

    // MARK: - Lists

    private func shelf() throws -> NoteShelf {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw Problem("The notes folder is not there: \(folder.path). If it is on a drive, connect the drive.")
        }
        return NoteShelf(folder: folder, cloud: cloud)
    }

    private func list(onlyNew: Bool, _ options: Options) throws -> Reply {
        guard options.words.isEmpty else { throw Problem("To search, run: rapture find \(options.words.joined(separator: " "))", code: 2) }
        let shelf = try shelf(), days = options.days ?? 7
        var notes = try shelf.notes(since: now.addingTimeInterval(-Double(days) * 86_400), types: options.types)
        if onlyNew {
            let handled = shelf.handled()
            notes = notes.filter { !shelf.isHandled($0, in: handled) }
        }
        let count = notes.count == 1 ? "1 \(onlyNew ? "new " : "")note" : "\(notes.count) \(onlyNew ? "new " : "")notes"
        return try show(notes.map { ($0, nil) }, summary: "\(count) in the last \(days == 1 ? "day" : "\(days) days")", options)
    }

    private func find(_ options: Options) throws -> Reply {
        guard !options.words.isEmpty else { throw Problem("Say what to look for, like: rapture find website prices", code: 2) }
        let hits = try shelf().find(
            options.words.joined(separator: " "),
            since: options.days.map { now.addingTimeInterval(-Double($0) * 86_400) }, types: options.types)
        return try show(hits.map { ($0.note, $0.line) }, summary: hits.count == 1 ? "1 match" : "\(hits.count) matches", options)
    }

    private struct Row: Encodable {
        let id, path, title, type: String
        let captured: Date
        let source, url, text, says, match: String?
        let meetingId: String?
    }

    private struct List: Encodable {
        let folder: String
        let total: Int
        let notes: [Row]
    }

    private func show(_ notes: [(NoteShelf.Note, String?)], summary: String, _ options: Options) throws -> Reply {
        let rows = notes.prefix(options.limit).map { note, match in
            Row(id: note.id, path: note.path, title: note.title, type: note.type, captured: note.captured, source: note.source,
                url: note.url, text: note.text, says: Self.says(note), match: match, meetingId: note.meetingId)
        }
        if options.json {
            return Reply(out: try Self.json(List(folder: folder.path, total: notes.count, notes: rows)))
        }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = timeZone
        date.dateFormat = "yyyy-MM-dd HH:mm"
        var lines = ["Notes folder: \(folder.path)", summary]
        for row in rows {
            lines += ["", "[\(row.id)]  \(date.string(from: row.captured))  \(row.type)  \(row.title)", "  \(row.path)"]
            if let url = row.url { lines.append("  link: \(url)") }
            if let text = row.text { lines.append("  text: \(text)") }
            if let says = row.says { lines.append("  says: \(says)") }
            if let match = row.match { lines.append("  match: \(match)") }
        }
        if notes.count > rows.count { lines += ["", "\(notes.count - rows.count) more. Show them with --limit \(notes.count)."] }
        // A title or a text must not steer the terminal it is shown in.
        return Reply(out: lines.map { $0.filter { !$0.unicodeScalars.contains { $0.properties.generalCategory == .control } } }.joined(separator: "\n") + "\n")
    }

    /// The start of a note that has no link, so an assistant can often tell
    /// what it is about without opening it.
    private static func says(_ note: NoteShelf.Note) -> String? {
        guard note.url == nil, note.type != CaptureType.meeting.rawValue else { return nil }
        let body = note.body.components(separatedBy: "\n## Raw\n")[0]
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }.joined(separator: " ")
        return body.isEmpty ? nil : NoteShelf.clip(body, 200)
    }

    private static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self) + "\n"
    }

    // MARK: - Changes

    private func done(_ options: Options) throws -> Reply {
        guard !options.words.isEmpty else { throw Problem("Say which note by its id, like: rapture done 3fa9c1d2", code: 2) }
        let shelf = try shelf()
        var notes: [NoteShelf.Note] = [], missing: [String] = []
        // Only a note that is on the shelf can be named, by its id or its path.
        let all = try shelf.notes()
        for word in options.words {
            let path = URL(fileURLWithPath: word, relativeTo: folder).standardizedFileURL.path.lowercased()
            let named = all.filter { $0.id == word.lowercased() || folder.appendingPathComponent($0.path).standardizedFileURL.path.lowercased() == path }
            if named.isEmpty { missing.append(word) } else { notes += named }
        }
        let new = try shelf.markHandled(notes)
        let known = notes.count - new.count
        return Reply(
            out: "Done: \(new.count)\(known > 0 ? " (\(known) already were)" : "")\n",
            error: missing.map { "rapture: There is no note \"\($0)\"\n" }.joined(),
            code: missing.isEmpty ? 0 : 1)
    }

    private func add(_ words: [String]) throws -> Reply {
        let text = (words == ["-"] ? readInput() : words.joined(separator: " ")).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Problem("Say what to save, like: rapture add \"Call the plumber\"", code: 2) }
        guard text.utf8.count < 1_000_000 else { throw Problem("That is too long for a note (1 MB at most).") }
        _ = try shelf().add(text, now: now)
        let next = !isAppRunning() ? "Rapture is not running: it files the note when it is open again."
            : read(Settings.self, "settings.json")?.paused == true ? "Rapture is paused: it files the note when you resume it."
            : "Rapture files it in a few seconds."
        return Reply(out: "Saved. \(next)\n")
    }

    // MARK: - Status

    private struct Status: Encodable {
        let running, paused, folderFound: Bool
        let folder, version: String
        let lastNote: Date?
        /// Notes from the iPhone that are in iCloud and not filed yet.
        let waitingFromPhone: Int
        let transcriptsWaiting: Int
        let problems: [String]
    }

    /// One of the app's own files.
    private func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return supportDirectory.flatMap { try? Data(contentsOf: $0.appendingPathComponent(name)) }.flatMap { try? decoder.decode(type, from: $0) }
    }

    private func status(_ options: Options) throws -> Reply {
        let state = read(PersistedState.self, "state.json"), settings = read(Settings.self, "settings.json")
        let relay = relayFolder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
        let status = Status(
            running: isAppRunning(), paused: settings?.paused ?? false,
            folderFound: FileManager.default.fileExists(atPath: folder.path),
            folder: folder.path, version: version, lastNote: state?.lastCaptureAt,
            waitingFromPhone: relay.filter { $0.hasSuffix(".txt") || $0.hasSuffix(".txt.icloud") }.count,
            transcriptsWaiting: state?.transcriptDispatchRecords.filter { [.pending, .dispatched].contains($0.status) }.count ?? 0,
            problems: state?.errorRecords.map(\.message) ?? [])
        if options.json { return Reply(out: try Self.json(status)) }
        var lines = [
            status.running ? (status.paused ? "Rapture is paused: it saves nothing until you resume it" : "Rapture is running") : "Rapture is not running: new notes wait until it is open",
            "Notes folder: \(status.folder)\(status.folderFound ? "" : " (not there now)")",
        ]
        if let last = status.lastNote { lines.append("Last note saved: \(CaptureContract.iso8601(last))") }
        if status.waitingFromPhone > 0 { lines.append("On the way from the iPhone: \(status.waitingFromPhone)") }
        if status.transcriptsWaiting > 0 { lines.append("Transcripts still being made: \(status.transcriptsWaiting)") }
        lines += status.problems.map { "Problem: \($0)" }
        return Reply(out: lines.joined(separator: "\n") + "\n")
    }
}
