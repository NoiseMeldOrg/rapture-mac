import Foundation

/// The toggle-enable decision, extracted from the Settings view so it's
/// testable with a fake client and injected prompt closures. This is the ONLY
/// place the app ever requests EventKit access — never at launch, never from
/// the filing path.
@MainActor
enum HandoffEnableFlow {
    struct Result: Equatable {
        /// True when the toggle may persist ON.
        var enabled: Bool
        /// A caption-worthy error when the grant was declined or missing.
        var error: String?
    }

    /// Shown next to an "Open System Settings" button.
    nonisolated static func notAllowed(_ kind: HandoffKind) -> String {
        kind == .reminder
            ? "Your Mac doesn't allow Rapture to use Reminders. Turn Rapture on under Privacy & Security > Reminders, then try again."
            : "Your Mac doesn't allow Rapture to use your calendar. Turn Rapture on under Privacy & Security > Calendars, then try again."
    }

    static func enable(
        kind: HandoffKind,
        client: any EventKitClient,
        prePrompt: @MainActor () -> Bool,
        showDenied: @MainActor () -> Void
    ) async -> Result {
        switch client.authorizationStatus(for: kind) {
        case .authorized:
            return Result(enabled: true, error: nil)
        case .notDetermined:
            // Pre-prompt first (house pattern): the OS dialog must never appear
            // unexplained. Cancelling the pre-prompt aborts silently.
            guard prePrompt() else { return Result(enabled: false, error: nil) }
            if await client.requestAccess(for: kind) {
                return Result(enabled: true, error: nil)
            }
            showDenied()
            return Result(
                enabled: false,
                error: notAllowed(kind)
            )
        case .denied:
            showDenied()
            return Result(
                enabled: false,
                error: notAllowed(kind)
            )
        }
    }
}
