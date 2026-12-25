import Foundation

/// Small pieces of wording shared by the menu, Activity and setup.
enum NoteWords {
    /// A note's title without the date its file name starts with:
    /// "2026-12-25 Rent is due" → "Rent is due". A plain text note, named by
    /// its time alone, becomes "Note from Dec 25 at 9:32 AM".
    nonisolated static func title(of fileName: String) -> String {
        let name = fileName.hasSuffix(".md") || fileName.hasSuffix(".txt")
            ? (fileName as NSString).deletingPathExtension : fileName
        if name.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}Z(-\d+)?$"#, options: .regularExpression) != nil,
           let date = RelayWatcher.parseRelayTimestamp(name) {
            return "Note from \(date.formatted(date: .abbreviated, time: .shortened))"
        }
        guard let range = name.range(of: #"^\d{4}-\d{2}-\d{2} (?=\S)"#, options: .regularExpression) else { return name }
        return String(name[range.upperBound...])
    }

    nonisolated static func title(of note: URL) -> String { title(of: note.lastPathComponent) }

    /// "just now", "7 minutes ago". Never "in 0 seconds".
    nonisolated static func ago(_ date: Date, now: Date = Date()) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// Ends a reason with a period, so it can sit in front of another sentence.
    nonisolated static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return "" }
        return ".!?…".contains(last) ? trimmed : trimmed + "."
    }

    nonisolated static func count(_ n: Int, _ one: String, _ many: String) -> String {
        "\(n) \(n == 1 ? one : many)"
    }
}
