import CryptoKit
import Foundation

/// The notes folder as the `rapture` command sees it: read the notes, look
/// something up, mark a note as handled, drop a new one in. Reads only what
/// the app has already written, and never opens a network connection.
nonisolated struct NoteShelf {
    /// The notes folder.
    let folder: URL
    var cloud: CloudFiles = .live
    var fileManager: FileManager { .default }

    /// The folders the app files notes in. Files outside them are the user's.
    static let folders = ["Notes", "Tasks", "Ideas", "Journal", "Links", "Meetings"]
    /// The list of handled notes, one path per line. The same file the examples
    /// for OpenClaw, Hermes and Claude Code have always used, so they all agree
    /// on what is done.
    static let handledFileName = "processed-log.md"

    struct Note: Equatable {
        /// Path inside the notes folder: `Links/2026-12-26 A title.md`.
        let path: String
        let title: String
        let type: String
        let source: String?
        let captured: Date
        /// The link of a link note.
        let url: String?
        /// Path inside the notes folder of the transcript, or of the article or
        /// post text, that was saved for a link.
        let text: String?
        let meetingId: String?
        let body: String

        /// What `handled` remembers. A meeting is renamed when its summary
        /// arrives, so its id counts and not its path.
        var key: String { meetingId.map { "meeting:\($0)" } ?? path }

        /// A short name for the note, for `done`. Titles come from web pages,
        /// and one with `$(…)` in it must never end up in a shell command.
        var id: String { SHA256.hash(data: Data(key.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined() }
    }

    // MARK: - Reading

    /// Every note captured since `since`, newest first.
    /// Throws when macOS does not let this program read the folder: an empty
    /// list would say that there are no notes.
    func notes(since: Date? = nil, types: Set<String> = []) throws -> [Note] {
        try Self.folders.flatMap { name -> [Note] in
            let directory = folder.appendingPathComponent(name, isDirectory: true)
            let files: [String]
            do {
                files = try fileManager.contentsOfDirectory(atPath: directory.path)
            } catch CocoaError.fileReadNoSuchFile {
                files = []
            }
            return files.compactMap { file in
                guard file.hasSuffix(".md"), !file.hasPrefix(".") else { return nil }
                // The date in the name is the day of the capture where the user
                // was, read here as midnight in London. Two days of room cover
                // the rest of that day and every time zone, and skipping older
                // files saves opening hundreds of notes.
                if let since, let day = Self.day(ofFileName: file), day < since.addingTimeInterval(-2 * 86_400) { return nil }
                return note(at: "\(name)/\(file)")
            }
        }
        .filter { note in since.map { note.captured >= $0 } ?? true }
        .filter { types.isEmpty || types.contains($0.type) }
        .sorted { ($0.captured, $0.path) > ($1.captured, $1.path) }
    }

    /// One note, or nil for a file that the app did not write (an index, a note
    /// of the user's own) or that iCloud has not brought yet.
    func note(at path: String) -> Note? {
        let url = folder.appendingPathComponent(path)
        guard !cloud.isUndelivered(url), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return Self.parse(text, path: path)
    }

    static func parse(_ text: String, path: String) -> Note? {
        guard text.hasPrefix("---\n"), let end = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex)
        else { return nil }
        var fields: [String: String] = [:]
        for line in text[text.index(text.startIndex, offsetBy: 4)..<end.lowerBound].split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let type = fields["type"], let stamp = fields["captured"], let captured = ISO8601DateFormatter().date(from: stamp)
        else { return nil }
        let body = String(text[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return Note(
            path: path, title: title(of: fields["raw_media"] == nil ? "" : body, fileName: (path as NSString).lastPathComponent), type: type,
            source: fields["source"], captured: captured, url: fields["raw_media"],
            text: fields["raw_media"] == nil ? nil : savedText(in: body, folder: (path as NSString).deletingLastPathComponent),
            meetingId: fields["meeting_id"], body: body)
    }

    /// A link's title is whole in the note's heading and may be cut short in
    /// the file name.
    static func title(of body: String, fileName: String) -> String {
        guard body.hasPrefix("# "), let heading = body.split(separator: "\n").first else { return title(ofFileName: fileName) }
        return heading.dropFirst(2).trimmingCharacters(in: .whitespaces)
    }

    /// `2026-12-26 A title.md` is "A title".
    static func title(ofFileName name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return day(ofFileName: name) == nil ? base : String(base.dropFirst(11))
    }

    static func day(ofFileName name: String) -> Date? {
        guard name.count > 11, name.dropFirst(10).first == " " else { return nil }
        return try? Date(String(name.prefix(10)), strategy: .iso8601.year().month().day())
    }

    /// The best saved text of a link note: a finished transcript when there is
    /// one, else the first thing under `Media:`.
    static func savedText(in body: String, folder: String) -> String? {
        var media: String?
        for line in body.split(separator: "\n") {
            guard let open = line.range(of: "](<Media/"), let close = line.range(of: ">)", range: open.upperBound..<line.endIndex)
            else { continue }
            let name = String(line[open.upperBound..<close.lowerBound])
            // The app saves it right there. Anything else is somebody's trick.
            guard !name.contains("/") else { continue }
            let path = "\(folder)/Media/\(name)"
            if line.hasPrefix("Transcript:") { return path }
            if media == nil { media = path }
        }
        return media
    }

    // MARK: - Searching

    struct Hit {
        let note: Note
        let score: Int
        /// The line with the first match, for a reader who has to choose.
        let line: String?
    }

    /// Notes with these words, best first. A word in the title counts most.
    /// Words are looked for in the note and in the text saved for a link.
    func find(_ query: String, since: Date? = nil, types: Set<String> = []) throws -> [Hit] {
        let words = Self.words(query).split(separator: " ").map { " " + $0 }
        guard !words.isEmpty else { return [] }
        return try notes(since: since, types: types).compactMap { note in
            let title = Self.words(note.title)
            var text = note.body
            if let saved = note.text {
                let url = folder.appendingPathComponent(saved)
                if !cloud.isUndelivered(url), let more = try? String(contentsOf: url, encoding: .utf8) { text += "\n" + more }
            }
            let folded = Self.words(text)
            var score = 0, found = 0
            for word in words {
                let inTitle = title.contains(word), inText = folded.contains(word)
                if inTitle || inText { found += 1 }
                score += (inTitle ? 5 : 0) + (inText ? 1 : 0)
            }
            // Most of the words must be there, or a long transcript matches everything.
            guard found * 2 > words.count || (words.count == 2 && found == 1 && score >= 5) else { return nil }
            let line = text.split(separator: "\n").first { line in
                let line = Self.words(String(line)); return words.contains { line.contains($0) }
            }
            return Hit(note: note, score: score + (found == words.count ? 10 : 0), line: line.map { Self.clip(String($0), 160) })
        }
        .sorted { ($0.score, $0.note.captured) > ($1.score, $1.note.captured) }
    }

    /// The words of a text with one space before each, in lower case and
    /// without accents. " " + a word then finds the starts of words: "price"
    /// finds "Prices", and "os" does not find "those".
    static func words(_ text: String) -> String {
        var out = ""
        var gap = true
        for scalar in text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).unicodeScalars {
            // "don't" is one word.
            if scalar == "'" || scalar == "\u{2019}" { continue }
            guard scalar.properties.isAlphabetic || scalar.properties.numericType != nil else { gap = true; continue }
            if gap { out.unicodeScalars.append(" "); gap = false }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    static func clip(_ text: String, _ length: Int) -> String {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.count > length ? line.prefix(length) + "…" : line
    }

    // MARK: - Handled

    private var handledFile: URL { folder.appendingPathComponent(Self.handledFileName) }

    func handled() -> Set<String> {
        guard let text = try? String(contentsOf: handledFile, encoding: .utf8) else { return [] }
        return Set(text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    /// Remembers notes as handled. Appends, so two assistants at work at the
    /// same time never lose each other's lines. Returns the new ones.
    @discardableResult
    func markHandled(_ notes: [Note]) throws -> [Note] {
        let known = handled()
        let new = notes.filter { !known.contains($0.key) && !known.contains($0.path) }
        guard !new.isEmpty else { return [] }
        let lines = new.map { $0.key + "\n" }.joined()
        let descriptor = open(handledFile.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // A list that somebody edited may end without a line break.
        let existing = (try? Data(contentsOf: handledFile)) ?? Data()
        try handle.write(contentsOf: Data(((existing.isEmpty || existing.last == 0x0A) ? "" : "\n").utf8) + Data(lines.utf8))
        return new
    }

    func isHandled(_ note: Note, in handled: Set<String>) -> Bool {
        handled.contains(note.key) || handled.contains(note.path)
    }

    // MARK: - Adding

    /// Puts a new note in the root of the notes folder, where the app picks it
    /// up, sorts it and files it. It appears under its final name in one step.
    func add(_ text: String, now: Date = Date()) throws -> URL {
        guard fileManager.fileExists(atPath: folder.path) else { throw CocoaError(.fileNoSuchFile) }
        let stamp = CaptureContract.iso8601(now).replacingOccurrences(of: ":", with: "-")
        var url = folder.appendingPathComponent("\(stamp).txt"), number = 1
        while fileManager.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(stamp)-\(number).txt"); number += 1
        }
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }
}
