import Foundation
import Testing
@testable import VidKeep

@Test func preciseClipTime() throws {
    let seconds = try DownloadClip.parseTime("01:02:03.125")
    #expect(seconds == 3723.125)
    #expect(DownloadClip.formattedTime(seconds) == "01:02:03.125")
}

@Test(arguments: ["-1", "02:60", "00:60:00", "00:10.0001", "604801"])
func invalidTime(_ time: String) {
    #expect(throws: DownloadOptionError.self) { try DownloadClip.parseTime(time) }
}

@Test func subtitleOnlyOptions() throws {
    var options = DownloadMediaOptions(kind: .subtitles)
    #expect(throws: DownloadOptionError.self) { try options.validate() }
    options.subtitleLanguage = "zh.*,en"
    try options.validate()
    options.clip = DownloadClip(start: 1, end: 4, accurate: true)
    #expect(throws: DownloadOptionError.self) { try options.validate() }
}

@Test func inactiveControlsDoNotForkTasks() {
    let disabled = DownloadMediaOptions(audioFormat: .mp3, includeAutomaticSubtitles: true)
    #expect(disabled.cacheKey == DownloadMediaOptions.standard.cacheKey)
}

private func temporaryFolder() throws -> URL {
    let path = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(path) }
    return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
}

@Test func queuePersistence() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let entries = [DownloadQueueArchive.Entry(id: UUID(), url: URL(string: "https://example.org/clip")!,
        destination: FileManager.default.temporaryDirectory.standardizedFileURL,
        quality: "original", options: .standard, title: "Example", state: .paused)]
    do {
        let archive = DownloadQueueArchive(directory: folder)
        let existing = try archive.load()
        #expect(existing.isEmpty)
        try archive.save(entries)
    }
    let loaded = try DownloadQueueArchive(directory: folder).load()
    #expect(loaded == entries)
}

@Test func queueRejectsSymlinkedDirectory() throws {
    let real = try temporaryFolder()
    let alias = try temporaryFolder()
    let fm = FileManager.default
    try fm.createDirectory(at: real, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: real) }
    try fm.createSymbolicLink(at: alias, withDestinationURL: real)
    defer { try? fm.removeItem(at: alias) }
    #expect(throws: (any Error).self) { try DownloadQueueArchive(directory: alias).load() }
    let remaining = try fm.contentsOfDirectory(atPath: real.path)
    #expect(remaining.isEmpty)
}
