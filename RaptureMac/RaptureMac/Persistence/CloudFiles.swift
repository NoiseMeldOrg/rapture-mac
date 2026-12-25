import Foundation
import OSLog

/// Files that iCloud (or another sync service) lists but has not delivered.
///
/// Older macOS versions showed such a file as `.name.icloud`. Newer ones show
/// it under its own name, with its real size and date, and only the
/// `SF_DATALESS` flag tells that there is nothing in it yet. Opening one waits
/// for the download, which may never come. So before any file in the iCloud
/// relay or in the notes folder is read, it is looked at here: one that isn't
/// here yet is asked for and left alone, and every read and copy runs on a
/// thread of its own, never on the main thread. In the relay, where the notes
/// from the iPhone arrive, `RelayFetcher` also reads it to make iCloud bring it.
///
/// macOS sets the flag itself and lets nobody else set it, so tests put their
/// own answers in.
nonisolated struct CloudFiles: Sendable {
    /// Looks at the flag. Never waits and never starts a download.
    var isUndelivered: @Sendable (URL) -> Bool
    /// Asks for the file and returns at once.
    var ask: @Sendable (URL) -> Void
    /// How long a read may take that turns out to wait after all, on a file
    /// that went away in this very moment or on a drive that stopped answering.
    /// Other notes may be waiting behind it.
    var limit: TimeInterval = 20

    static let live = CloudFiles(isUndelivered: hasNoData, ask: Requests.shared.ask)

    // MARK: - Reading

    /// The file's bytes, or `NotDeliveredYet`.
    func read(_ url: URL) async throws -> Data {
        try requireDelivered(url)
        return try await PatientRead.first(within: limit, key: url.path) { try Data(contentsOf: url) }
    }

    /// The meeting marker at the top of a relay file, nil when it has none.
    func meetingHeader(of url: URL) async throws -> MeetingMarker.Header? {
        try requireDelivered(url)
        return try await PatientRead.first(within: limit, key: url.path) { MeetingMarker.peek(fileAt: url) }
    }

    /// Asks for `url` and throws when it isn't here yet.
    func requireDelivered(_ url: URL, called what: String = "it") throws {
        guard isUndelivered(url) else { return }
        ask(url)
        throw NotDeliveredYet(what: what)
    }

    // MARK: - Copying

    /// Copies a recording. False when it isn't here yet or can't be copied.
    ///
    /// It appears under its own name only when it is complete: the app may be
    /// quit in the middle, and half a recording must never pass for a whole
    /// one, or the original would be removed.
    func copy(from source: URL, to destination: URL) async -> Bool {
        guard (try? requireDelivered(source)) != nil else { return false }
        return await PatientRead.toTheEnd {
            let fm = FileManager.default
            guard fm.fileExists(atPath: source.path), !fm.fileExists(atPath: destination.path) else { return false }
            let unfinished = destination.deletingLastPathComponent()
                .appendingPathComponent(".\(destination.lastPathComponent).rapture-unfinished")
            try? fm.removeItem(at: unfinished) // left by a copy that was cut off
            do {
                try fm.copyItem(at: source, to: unfinished)
                try fm.moveItem(at: unfinished, to: destination)
                return true
            } catch {
                try? fm.removeItem(at: unfinished)
                return false
            }
        }
    }

    /// iCloud may still be settling a file that just came, so a copy that
    /// fails gets one more chance.
    func copyWithRetry(from source: URL, to destination: URL, after delay: TimeInterval = RelayFiler.audioRetryDelay) async -> Bool {
        if await copy(from: source, to: destination) { return true }
        try? await Task.sleep(for: .seconds(delay))
        return await copy(from: source, to: destination)
    }

    // MARK: - The real thing

    @Sendable private static func hasNoData(_ url: URL) -> Bool {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return false }
        return info.st_flags & UInt32(SF_DATALESS) != 0
    }

    /// Asks iCloud, at most once a minute for the same file.
    private nonisolated final class Requests: @unchecked Sendable {
        static let shared = Requests()
        private static let log = Logger(subsystem: "noisemeld.RaptureMac", category: "CloudFiles")
        private static let spacing: TimeInterval = 60

        private let lock = NSLock()
        private var askedAt: [String: Date] = [:]
        private let queue = OperationQueue()
        private init() {}

        @Sendable func ask(_ url: URL) {
            let now = Date()
            let isDue = lock.withLock {
                askedAt = askedAt.filter { now.timeIntervalSince($0.value) < Self.spacing }
                guard askedAt[url.path] == nil else { return false }
                askedAt[url.path] = now
                return true
            }
            guard isDue else { return }
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
            } catch {
                // Another app's container may refuse that. Saying that we are
                // about to read the file asks for it too. This form comes back
                // at once; the older one blocks a thread until the file is here.
                Self.log.info("asking for \(url.lastPathComponent, privacy: .public) another way: \(error.localizedDescription, privacy: .public)")
                NSFileCoordinator().coordinate(with: [.readingIntent(with: url)], queue: queue) { error in
                    if let error { Self.log.info("\(url.lastPathComponent, privacy: .public) didn't come: \(error.localizedDescription, privacy: .public)") }
                }
            }
        }
    }
}
