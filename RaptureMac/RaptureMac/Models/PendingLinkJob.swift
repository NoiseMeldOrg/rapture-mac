import Foundation

/// A link whose text was still to be fetched when an update restarted the app.
/// Written only for that restart and picked up right after it.
struct PendingLinkJob: Codable, Sendable, Equatable {
    var fingerprint: String
    /// `CaptureType` raw value: `.youtubeLink` or `.articleLink`.
    var type: String
    var rawMedia: String
    var capturedAt: Date
    var noteRelativePaths: [String]
}
