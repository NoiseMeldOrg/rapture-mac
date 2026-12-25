import Foundation

/// The places offered in setup's "Where should your notes go?", best first.
/// Pure; the view supplies what was found on this Mac.
struct FolderOffer: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Where notes already go.
        case current
        case vault
        /// The app's own folder in Documents.
        case standard
        case synced
        /// Any other folder, picked by hand.
        case picked
    }

    let kind: Kind
    let title: String
    let detail: String
    let url: URL
    let available: Bool

    var id: String { url.path }

    /// - Parameter answered: the person already chose a place (or has been
    ///   using the app). Then that place comes first, so running setup again
    ///   and clicking Continue never moves anyone's notes. A folder that is
    ///   not the app's own was picked by someone, so it comes first even when
    ///   the question still looks open.
    static func offers(
        current: URL?,
        standard: URL,
        detected: [DetectedDestination],
        answered: Bool
    ) -> [FolderOffer] {
        var result: [FolderOffer] = []
        if let current, answered || !DestinationNudge.isDefault(current, defaultFolder: standard) {
            result.append(FolderOffer(
                kind: .current, title: "Keep \(current.lastPathComponent)",
                detail: "Your notes go here now, \(FolderWords.place(of: current)).",
                url: current, available: true))
        }
        let vaults = detected.filter(\.isVault)
        for vault in vaults.filter(\.reachable) + vaults.filter({ !$0.reachable }) {
            result.append(FolderOffer(
                kind: .vault, title: vault.name,
                detail: vault.reachable
                    ? "Your Obsidian vault. Rapture makes a folder in it called \(Containment.defaultContainerName) and saves only there."
                    : "Your Obsidian vault. Connect its drive to use it.",
                url: vault.path, available: vault.reachable))
        }
        let ownFolder = FolderOffer(
            kind: .standard, title: standard.lastPathComponent,
            detail: "A folder just for Rapture, \(FolderWords.place(of: standard)).",
            url: standard, available: true)
        // A vault on an unplugged drive can't be the suggestion.
        let firstUnavailable = result.firstIndex { !$0.available } ?? result.endIndex
        result.insert(ownFolder, at: firstUnavailable)
        for root in detected where !root.isVault {
            result.append(FolderOffer(
                kind: .synced, title: root.name,
                detail: root.source == .iCloudDrive
                    ? "Rapture makes a folder in it called \(Containment.defaultContainerName). You can read your notes on your iPhone too, in the Files app."
                    : "Rapture makes a folder in it called \(Containment.defaultContainerName). Your notes sync with the rest of your \(root.name).",
                url: root.path, available: root.reachable))
        }
        var seen = Set<String>()
        return result.filter { seen.insert(OutputFolderMigrator.normalize($0.url).path).inserted }
    }

    /// The first place that can be used now.
    static func suggestion(in offers: [FolderOffer]) -> FolderOffer? {
        offers.first(where: \.available)
    }
}
