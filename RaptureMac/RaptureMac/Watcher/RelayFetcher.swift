import Foundation
import OSLog

/// Makes iCloud bring files of the relay that it lists but has not delivered,
/// by reading their first byte.
///
/// Asking macOS for a file (`CloudFiles.ask`) should be enough. But when that
/// does nothing there is no error, and the note would wait for good. Reading is
/// the way that is known to work, so both are done. The read may hang, so it
/// has a thread of its own and nobody waits for its result: the next scan sees
/// whether the file is here.
///
/// A phone that was offline for a week can leave many files at once. They are
/// brought a few at a time, the newest first.
nonisolated final class RelayFetcher: @unchecked Sendable {
    private static let log = Logger(subsystem: "noisemeld.RaptureMac", category: "RelayFetcher")

    /// Files being brought at the same time.
    static let atOnce = 4
    /// After this long a read makes room for the next file, though it may hang
    /// on for longer.
    static let patience: TimeInterval = 20
    /// Reads that may hang in all. If this many do, iCloud isn't delivering, and
    /// one more would not help. When one ends, the next file gets its turn.
    static let mayHang = 12
    /// Files that came while Rapture was running have this much room more, so
    /// that a new note need not wait behind old ones that never come.
    static let roomForArrivals = 12
    /// A file whose read ended without bringing it is tried again after this.
    static let retryAfter: TimeInterval = 60

    private struct Read {
        let since: Date
        var hasBegun = false
    }
    private let lock = NSLock()
    private var reads: [String: Read] = [:]
    private var triedAt: [String: Date] = [:]

    /// - Parameter arrivals: files that came while Rapture was running.
    func fetch(_ names: [String], arrivals: Set<String>, in folder: URL, cloud: CloudFiles) {
        for name in take(from: names, arrivals: arrivals, now: Date()) {
            let url = folder.appendingPathComponent(name)
            cloud.ask(url)
            readFirstByte(of: url)
        }
    }

    /// The files whose turn it is, marked as being read.
    func take(from names: [String], arrivals: Set<String>, now: Date) -> [String] {
        lock.withLock {
            let present = Set(names)
            triedAt = triedAt.filter { present.contains($0.key) }
            // Those not tried yet first, then the longest ago. Names begin with
            // the time of the note, so the greatest is the newest, and a note
            // comes before its recording.
            let waiting = names
                .filter { reads[$0] == nil && (triedAt[$0].map { now.timeIntervalSince($0) >= Self.retryAfter } ?? true) }
                .sorted { a, b in
                    let (triedA, triedB) = (triedAt[a] ?? .distantPast, triedAt[b] ?? .distantPast)
                    return triedA == triedB ? a > b : triedA < triedB
                }
            var free = Self.atOnce - reads.values.count { now.timeIntervalSince($0.since) < Self.patience }
            var taken: [String] = []
            for name in waiting where free > 0 {
                let room = Self.mayHang + (arrivals.contains(name) ? Self.roomForArrivals : 0)
                guard reads.count < room else { continue }
                reads[name] = Read(since: now)
                triedAt[name] = now
                taken.append(name)
                free -= 1
            }
            return taken
        }
    }

    func ended(_ name: String) {
        lock.withLock { reads[name] = nil }
    }

    private func readFirstByte(of url: URL) {
        let name = url.lastPathComponent
        Task.detached(priority: .utility) { [self] in
            // A key of its own: a hanging request must not hold up the real
            // read once the file is here.
            _ = try? await PatientRead.first(within: Self.patience, key: "ask " + url.path) { [self] in
                lock.withLock { reads[name]?.hasBegun = true }
                defer { ended(name) }
                do {
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    _ = try file.read(upToCount: 1)
                    Self.log.info("\(name, privacy: .public) can be read now")
                } catch {
                    Self.log.info("\(name, privacy: .public) didn't come: \(error.localizedDescription, privacy: .public)")
                }
            }
            // Refused, because an earlier read of this file still hangs.
            lock.withLock { if reads[name]?.hasBegun == false { reads[name] = nil } }
        }
    }
}
