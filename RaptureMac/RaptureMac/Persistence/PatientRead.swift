import Foundation

/// Reads a file that iCloud may still have to deliver. Such a read blocks until
/// the file is there, which can be never, and the note folder's one-at-a-time
/// lock is held meanwhile. After `limit` the caller stops waiting and tries
/// again later; the blocked read ends on its own.
enum PatientRead {
    nonisolated static let limit: TimeInterval = 60

    struct TookTooLong: LocalizedError {
        var errorDescription: String? { "iCloud hasn't delivered it yet." }
    }

    nonisolated static func data(at url: URL, limit: TimeInterval = PatientRead.limit) async throws -> Data {
        try await first(within: limit) { try Data(contentsOf: url) }
    }

    /// The result of `work`, or `TookTooLong` when it is not there in time.
    /// `work` runs on a thread that may block and cannot be cancelled.
    nonisolated static func first<T: Sendable>(within limit: TimeInterval, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let answer = OneAnswer(continuation)
            DispatchQueue.global(qos: .utility).async { answer.give(Result(catching: work)) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit) { answer.give(.failure(TookTooLong())) }
        }
    }

    private final class OneAnswer<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?
        nonisolated init(_ continuation: CheckedContinuation<T, any Error>) { self.continuation = continuation }
        nonisolated func give(_ result: Result<T, any Error>) {
            lock.lock()
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(with: result)
        }
    }
}
