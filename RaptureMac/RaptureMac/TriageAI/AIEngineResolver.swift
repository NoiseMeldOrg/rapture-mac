import Foundation

/// Pure engine resolution: Apple on-device first (private, free), else the
/// BYO-key Anthropic engine, else none with an honest reason for the Settings
/// status line. When the user chose Claude (`preferClaude`), a usable key
/// wins and Apple becomes the fallback. Truth-table tested.
enum AIEngineResolver {
    enum Resolution: Equatable, Sendable {
        case apple
        case anthropic
        case none(reason: String)
    }

    /// - Parameter keyRejected: a prior 401 latched until the key is re-saved,
    ///   so a bad key never hammers the API once per capture.
    nonisolated static func resolve(
        appleAvailable: Bool,
        appleUnavailableReason: String?,
        hasAPIKey: Bool,
        keyRejected: Bool,
        preferClaude: Bool = false
    ) -> Resolution {
        if preferClaude && hasAPIKey && !keyRejected { return .anthropic }
        if appleAvailable { return .apple }
        if hasAPIKey && !keyRejected { return .anthropic }

        let appleReason = appleUnavailableReason ?? "Apple Intelligence isn't available on this Mac"
        let keyReason: String
        if !hasAPIKey {
            keyReason = "no Claude key is saved"
        } else {
            keyReason = "Claude didn't accept the saved key"
        }
        return .none(reason: "\(appleReason), and \(keyReason).")
    }
}
