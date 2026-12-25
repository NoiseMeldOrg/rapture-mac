import Foundation
import OSLog

/// Persisted record of relay files already filed into the output folder, so app
/// restarts and iCloud re-syncs never duplicate a note. Sibling to
/// `ContentDedupCache`, but keyed by relay filename: the iPhone overwrites the same
/// relay name on a re-send, so the name is the dedup identity.
///
/// The ledger closes the crash window between "note filed" and "relay copy
/// deleted": the processor records here (persisted synchronously via `StateStore`)
/// before deleting the relay copy, so a crash in between resumes as "delete only,
/// never re-file". Deleting the relay copy is what normally stops re-processing;
/// the ledger is the belt-and-suspenders guard.
@MainActor
final class RelayFiledLedger {
    nonisolated static let log = Logger(subsystem: "noisemeld.RaptureMac", category: "RelayFiledLedger")

    /// Ninety days. iCloud can resurrect long-deleted items during account sync
    /// reconciliation; filenames are timestamped so a true same-name re-arrival is a
    /// re-sync, not a new note. Storage cost at the cap is trivial.
    nonisolated static let ttl: TimeInterval = 90 * 24 * 60 * 60

    /// Hard ceiling on entries kept in state.json. FIFO eviction; same safety-net
    /// rationale as `ContentDedupCache.capacity`.
    nonisolated static let capacity = 500

    private let stateStore: StateStore
    private let clock: @Sendable () -> Date

    init(stateStore: StateStore, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.stateStore = stateStore
        self.clock = clock
    }

    func record(relayFilename: String, fileDate: Date? = nil, isMeetingPart: Bool = false) {
        let now = clock()
        stateStore.update { state in
            state.relayFiledRecords = Self.appendEntry(
                into: state.relayFiledRecords,
                relayFilename: relayFilename,
                fileDate: fileDate,
                isMeetingPart: isMeetingPart,
                now: now
            )
        }
    }

    func entry(relayFilename: String) -> RelayFiledEntry? {
        let now = clock()
        return stateStore.state.relayFiledRecords.last {
            $0.relayFilename == relayFilename && $0.filedAt.addingTimeInterval(Self.ttl) > now
        }
    }

    func contains(relayFilename: String) -> Bool {
        Self.matches(
            entries: stateStore.state.relayFiledRecords,
            relayFilename: relayFilename,
            now: clock()
        )
    }

    // MARK: - Pure helpers (testable without StateStore)

    nonisolated static func appendEntry(
        into entries: [RelayFiledEntry],
        relayFilename: String,
        fileDate: Date? = nil,
        isMeetingPart: Bool? = nil,
        now: Date
    ) -> [RelayFiledEntry] {
        var kept = entries.filter { $0.filedAt.addingTimeInterval(ttl) > now }
        // Refresh an existing key instead of appending a duplicate.
        kept.removeAll { $0.relayFilename == relayFilename }
        kept.append(RelayFiledEntry(relayFilename: relayFilename, filedAt: now, fileDate: fileDate, isMeetingPart: isMeetingPart))
        if kept.count > capacity {
            kept.removeFirst(kept.count - capacity)
        }
        return kept
    }

    /// True for a file that iCloud lists again although it is saved: bringing
    /// it would only be to throw it away. When in doubt it is brought. A small
    /// file too many costs nothing, a summary too few is lost.
    nonisolated static func isOnlyACopy(
        _ entry: RelayFiledEntry, date: Date?, isKnownMeeting: Bool
    ) -> Bool {
        // A recording is never saved a second time under the same name.
        if entry.relayFilename.lowercased().hasSuffix(".m4a") { return true }
        // An ordinary note goes by its name alone, like in `RelayProcessor`.
        if entry.isMeetingPart == false { return true }
        if entry.isMeetingPart == true || isKnownMeeting {
            // state.json keeps whole seconds.
            guard let date, let filed = entry.fileDate else { return false }
            return abs(date.timeIntervalSince(filed)) < 1.5
        }
        guard let date else { return false }
        return date <= entry.filedAt
    }

    nonisolated static func matches(
        entries: [RelayFiledEntry],
        relayFilename: String,
        now: Date
    ) -> Bool {
        entries.contains { entry in
            entry.relayFilename == relayFilename
                && entry.filedAt.addingTimeInterval(ttl) > now
        }
    }
}
