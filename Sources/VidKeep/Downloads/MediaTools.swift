import Foundation

/// Use the same executables for version checks, playlists and actual downloads.
/// A standalone app never mixes its media stack with another installation.
enum MediaTools {
    static let bundledDirectory: String? = {
        guard let bin = Bundle.main.resourceURL?.appendingPathComponent("bin", isDirectory: true),
              (try? bin.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        return bin.path
    }()

    private static let external = [
        "/usr/local/bin", "/opt/homebrew/bin", "/opt/local/bin",
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
    ]

    static var directories: [String] {
        bundledDirectory.map { [$0] } ?? external
    }

    static func path(_ name: String) -> String? {
        // aria2 is an optional add-on. It is never used to locate the other tools.
        let search = name == "aria2c" && bundledDirectory != nil ? directories + external : directories
        return search.map { $0 + "/" + name }.first(where: FileManager.default.isExecutableFile(atPath:))
    }
}
