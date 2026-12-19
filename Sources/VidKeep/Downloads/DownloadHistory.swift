import AppKit
import ImageIO

/// Remembers local completed files, never source links or sign-in data.
final class DownloadHistory {
    struct Entry: Codable {
        let id: UUID
        let file: URL
        let title: String
        let date: Date
    }
    private let defaults: UserDefaults
    private let key = "CompletedFilesV1"
    private(set) var entries: [Entry]
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        entries = Array(entries.filter { $0.file.isFileURL }.prefix(100))
    }
    func record(_ file: URL) {
        guard file.isFileURL else { return }
        entries.removeAll { $0.file.standardizedFileURL == file.standardizedFileURL }
        entries.insert(Entry(id: UUID(), file: file, title: file.deletingPathExtension().lastPathComponent, date: Date()), at: 0)
        entries = Array(entries.prefix(100)); save()
    }
    func clear() { entries = []; save() }
    func remove(_ id: UUID) { entries.removeAll { $0.id == id }; save() }
    private func save() {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}

/// In-memory previews. Thumbnail requests do not receive cookies or stored credentials.
final class DownloadPreviews {
    private var cached: [URL: NSImage] = [:]
    private var attempted: Set<URL> = []
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10; config.timeoutIntervalForResource = 12
        return URLSession(configuration: config)
    }()
    func image(for url: URL?) -> NSImage? { url.flatMap { cached[$0] } }
    func load(_ url: URL?, completion: @escaping () -> Void) {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil, !attempted.contains(url) else { return }
        attempted.insert(url)
        session.dataTask(with: url) { [weak self] data, response, _ in
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data, data.count <= 5_000_000,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 640,
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary) else { return }
            let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.cached.count >= 60 { self.cached.removeAll() }
                self.cached[url] = image; completion()
            }
        }.resume()
    }
    deinit { session.invalidateAndCancel() }
}
