import Foundation

/// One filed relay item, persisted in `state.json` so restarts and iCloud re-syncs
/// never file the same relay filename twice. Keyed by the relay file's
/// `lastPathComponent` (a re-send from the iPhone overwrites the same name, so the
/// name is the dedup identity). See `RelayFiledLedger`.
struct RelayFiledEntry: Codable, Sendable, Equatable {
    let relayFilename: String
    let filedAt: Date
    /// The file's own date when it was filed. The iPhone can write a meeting's
    /// new summary under an old name, and only the date tells the two apart
    /// without reading. Nil for recordings and in entries of older versions.
    var fileDate: Date? = nil
    /// Nil in entries of older versions.
    var isMeetingPart: Bool? = nil
}
