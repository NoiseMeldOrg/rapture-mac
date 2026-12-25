import Foundation

/// iCloud, or whoever syncs the folder, has not brought this file yet.
struct NotDeliveredYet: LocalizedError {
    var what = "it"
    var errorDescription: String? { "iCloud hasn't delivered \(what) yet." }
}

/// Runs work that may block for good, such as reading a file that iCloud still
/// has to bring, without anybody waiting for good. After `limit` the caller
/// goes on and tries again later; the blocked work ends on its own.
enum PatientRead {
    nonisolated static let limit: TimeInterval = 60

    /// The result of `work`, or `NotDeliveredYet` when it is not there in time.
    ///
    /// Every call gets a thread of its own. In the shared pool, 64 reads that
    /// never end would leave no thread for the next read, nor for the timer
    /// that is to end the wait.
    ///
    /// - Parameter key: what is being read. While an earlier try for the same
    ///   thing is still blocked, a new one fails at once instead of adding
    ///   another blocked thread every minute.
    nonisolated static func first<T: Sendable>(
        within limit: TimeInterval = PatientRead.limit, key: String? = nil, _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        if let key, blocked.contains(key) { throw NotDeliveredYet() }
        return try await withCheckedThrowingContinuation { continuation in
            let answer = OneAnswer(continuation)
            onItsOwnThread {
                answer.give(Result(catching: work))
                if let key { blocked.remove(key) }
            }
            timer.asyncAfter(deadline: .now() + limit) {
                // Marked first and taken back if the answer came in this very
                // moment: a file must never stay marked once its read is over.
                if let key { blocked.insert(key) }
                if !answer.give(.failure(NotDeliveredYet())), let key { blocked.remove(key) }
            }
        }
    }

    /// Like `first`, for work that must not be given up halfway, such as a
    /// copy: it has no limit, and it still never blocks the main thread.
    nonisolated static func toTheEnd<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            onItsOwnThread { continuation.resume(returning: work()) }
        }
    }

    private nonisolated static func onItsOwnThread(_ work: @escaping @Sendable () -> Void) {
        let thread = Thread(block: work)
        thread.name = "noisemeld.RaptureMac.PatientRead"
        thread.qualityOfService = .utility
        thread.start()
    }

    private nonisolated static let timer = DispatchQueue(label: "noisemeld.RaptureMac.PatientRead.timer")
    private nonisolated static let blocked = Keys()

    private nonisolated final class Keys: @unchecked Sendable {
        private let lock = NSLock()
        private var keys: Set<String> = []
        init() {}
        func contains(_ key: String) -> Bool { lock.withLock { keys.contains(key) } }
        func insert(_ key: String) { lock.withLock { _ = keys.insert(key) } }
        func remove(_ key: String) { lock.withLock { _ = keys.remove(key) } }
    }

    private nonisolated final class OneAnswer<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?
        init(_ continuation: CheckedContinuation<T, any Error>) { self.continuation = continuation }
        /// False when there was an answer already.
        @discardableResult
        func give(_ result: Result<T, any Error>) -> Bool {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(with: result)
            return waiting != nil
        }
    }
}
