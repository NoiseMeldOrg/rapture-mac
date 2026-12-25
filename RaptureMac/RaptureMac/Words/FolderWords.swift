import Foundation

/// Says where a folder is the way a person would: "in Documents", "in iCloud
/// Drive", "on the drive Backup". The full path stays available in Settings →
/// Advanced for anyone who needs it.
enum FolderWords {
    nonisolated static func place(
        of folder: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let path = folder.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path

        let iCloud = homePath + "/Library/Mobile Documents/com~apple~CloudDocs"
        if path == iCloud || path.hasPrefix(iCloud + "/") {
            return "in " + joined(["iCloud Drive"] + parents(of: path, below: iCloud))
        }
        let cloudStorage = homePath + "/Library/CloudStorage/"
        if path.hasPrefix(cloudStorage) {
            let rest = path.dropFirst(cloudStorage.count).split(separator: "/").map(String.init)
            let service = rest.first.map { cloudName($0) } ?? "cloud storage"
            return "in " + joined([service] + rest.dropFirst().dropLast().filter { $0 != "My Drive" })
        }
        if path.hasPrefix("/Volumes/") {
            let parts = path.dropFirst("/Volumes/".count).split(separator: "/").map(String.init)
            guard let drive = parts.first else { return "on another drive" }
            let folders = parts.dropFirst().dropLast()
            return folders.isEmpty ? "on the drive \(drive)" : "in \(joined(Array(folders))), on the drive \(drive)"
        }
        if path.hasPrefix(homePath + "/") {
            let folders = parents(of: path, below: homePath)
            return folders.isEmpty ? "in your home folder" : "in " + joined(folders)
        }
        let folders = path.split(separator: "/").map(String.init).dropLast()
        // Another person's or a sample home still reads as a place, not a path.
        if folders.first == "Users", folders.count >= 2 {
            return folders.count == 2 ? "in a home folder" : "in " + joined(Array(folders.dropFirst(2)))
        }
        return folders.isEmpty ? "on this Mac" : "in " + joined(Array(folders))
    }

    /// "Rapture Notes, in Documents"
    nonisolated static func name(of folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        "\(folder.lastPathComponent), \(place(of: folder, home: home))"
    }

    private nonisolated static func parents(of path: String, below root: String) -> [String] {
        Array(path.dropFirst(root.count).split(separator: "/").map(String.init).dropLast())
    }

    private nonisolated static func joined(_ folders: [String]) -> String {
        folders.joined(separator: " > ")
    }

    private nonisolated static func cloudName(_ entry: String) -> String {
        if entry.hasPrefix("GoogleDrive") { return "Google Drive" }
        if entry.hasPrefix("OneDrive") { return "OneDrive" }
        if entry.hasPrefix("Dropbox") { return "Dropbox" }
        return entry
    }
}
