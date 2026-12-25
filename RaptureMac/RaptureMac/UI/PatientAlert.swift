import AppKit

/// Alerts that wait for a click without holding anything up.
///
/// An alert opened from inside the main queue, which is where every `Task` and
/// every callback of Sparkle runs, keeps that queue until somebody clicks. So
/// no note was saved while one was open, for hours if nobody was at the Mac.
/// Opened from the run loop instead, the main queue goes on behind it.
@MainActor
enum PatientAlert {
    static func open(_ show: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(show) }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// The same for a question: only the caller waits for the answer.
    static func answer<T: Sendable>(to question: @escaping @MainActor () -> T) async -> T {
        await withCheckedContinuation { asker in
            open { asker.resume(returning: question()) }
        }
    }
}
