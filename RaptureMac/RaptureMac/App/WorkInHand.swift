import Foundation
import Observation

/// What Rapture is in the middle of, and whether it may start anything new.
/// Before an update restarts the app, it stops taking work, lets the work in
/// hand finish, and only then goes. Work that was not started is not lost: a
/// text is still in Messages, a note from the iPhone is still in iCloud, a
/// waiting note is still on this Mac, and each is met again after the restart.
///
/// Every job here has its own time limit or ends by itself, so waiting for
/// "nothing in hand" ends too. A job that only sleeps until its next try is
/// not work in hand; it is saved and goes on after the restart.
@Observable
@MainActor
final class WorkInHand {
    enum Kind: String, CaseIterable, Sendable {
        /// Saving or sorting a note, its AI request, reminder, event and reply;
        /// waiting notes; a photo that arrived late.
        case notes
        /// Moving the notes folder.
        case folderMove
        /// Getting the text of a link and putting it with its note.
        case links
        /// A video transcript, made by Claude Code in a process of its own.
        case transcript
    }

    private(set) var acceptsNewWork = true
    private(set) var counts: [Kind: Int] = [:]
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

    var isIdle: Bool { counts.isEmpty }

    /// Counts `body` as work in hand while it runs.
    func during<T>(_ kind: Kind, _ body: () async throws -> T) async rethrows -> T {
        begin(kind)
        defer { end(kind) }
        return try await body()
    }

    /// A question on screen is not work: an update must not wait for its
    /// answer. Work that asks one is set down until then.
    func setDown<T>(_ kind: Kind, while asking: () async -> T) async -> T {
        let isHeld = counts[kind] != nil
        if isHeld { end(kind) }
        defer { if isHeld { begin(kind) } }
        return await asking()
    }

    func begin(_ kind: Kind) {
        counts[kind, default: 0] += 1
    }

    func end(_ kind: Kind) {
        guard let count = counts[kind] else { return }
        counts[kind] = count > 1 ? count - 1 : nil
        guard isIdle else { return }
        let ready = waiting
        waiting.removeAll()
        ready.forEach { $0.resume() }
    }

    func stopTakingWork() { acceptsNewWork = false }
    func takeWorkAgain() { acceptsNewWork = true }

    /// Returns once nothing is in hand. Checks again after waking, so work
    /// that began in the meantime (a folder move the person started) counts.
    func whenIdle() async {
        while !isIdle {
            await withCheckedContinuation { waiting.append($0) }
        }
    }
}
