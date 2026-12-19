import Foundation
import CryptoKit
import Darwin

/// Private resumable media only. URLs, cookies and extraction JSON never belong in this store.
enum DownloadTaskStore {
    private static let fm = FileManager.default
    private static let owner = "local.cunpian.Downloader.tasks.v1"
    private static let rootName = ".cunpian-tasks"
    private static let lifetime: TimeInterval = 7 * 24 * 3600

    fileprivate struct Manifest: Codable {
        var owner: String
        var kind: String
        var updated: Date
        var videoID: String?
        var formats: [String]?
    }

    final class Lease {
        let directory: URL
        let resumed: Bool
        private var descriptor: Int32
        fileprivate var manifest: Manifest
        private let identity: ino_t
        private let mutex = NSRecursiveLock()

        /// The downloader borrows this open-file lock across spawn. If the parent dies,
        /// the cache remains busy until the last process using it exits.
        var childLockFD: Int32 {
            mutex.lock(); defer { mutex.unlock() }
            return descriptor
        }

        fileprivate init(directory: URL, descriptor: Int32, manifest: Manifest, resumed: Bool) throws {
            self.directory = directory
            self.descriptor = descriptor
            self.manifest = manifest
            self.resumed = resumed
            var info = stat()
            guard lstat(directory.path, &info) == 0 else { throw error("无法读取暂存目录") }
            identity = info.st_ino
        }

        private func validate() throws {
            guard descriptor >= 0, let info = safeDirectory(directory), info.st_ino == identity,
                  readManifest(directory)?.owner == owner else { throw error("暂存目录已变动，停止操作以保护文件") }
        }

        /// Invoke before starting any downloader. A changed selection must not reuse old bytes.
        func updateSelection(videoID: String?, formatIDs: [String]) throws {
            mutex.lock(); defer { mutex.unlock() }
            try validate()
            let hash: (String) -> String = { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
            let formats = formatIDs.sorted().map(hash)
            let id = videoID.map(hash)
            if manifest.videoID != id || manifest.formats != formats {
                try removeMedia(directory)
            }
            manifest.videoID = id
            manifest.formats = formats
            manifest.updated = Date()
            try writeManifest(manifest, directory)
        }

        func preserve() throws {
            mutex.lock(); defer { mutex.unlock() }
            try validate()
            guard manifest.kind == "download" else { try finish(); return }
            try sanitize(directory)
            if !containsMedia(directory) { try finish(); return }
            manifest.updated = Date()
            try writeManifest(manifest, directory)
            close()
        }

        func finish() throws {
            mutex.lock(); defer { mutex.unlock() }
            guard descriptor >= 0 else { return }
            let root = directory.deletingLastPathComponent()
            let retired = root.appendingPathComponent(".retired-" + UUID().uuidString, isDirectory: true)
            // Detach this directory from the lookup key before recursively removing any
            // files (including its lock). Other tasks can proceed during slow disk I/O.
            try withIndex(root) {
                try validate()
                guard renamex_np(directory.path, retired.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw fileError("无法清理暂存任务")
                }
            }
            try fm.removeItem(at: retired)
            close()
        }

        func close() {
            mutex.lock(); defer { mutex.unlock() }
            if descriptor >= 0 { Darwin.close(descriptor); descriptor = -1 }
        }
        deinit { close() }
    }

    static func acquire(url: URL, destination: URL, quality: DownloadQuality, options: DownloadMediaOptions = .standard, resume: Bool = true) throws -> Lease {
        let root = try prepareRoot(destination)
        let key = cacheKey(url: url, quality: quality, options: options)
        let directory = root.appendingPathComponent(key, isDirectory: true)
        let (fd, manifest) = try withIndex(root) {
            if !fm.fileExists(atPath: directory.path) {
                try createDirectoryAtomically(at: directory) { temp in
                    try writeManifest(Manifest(owner: owner, kind: "download", updated: Date()), temp)
                }
            }
            guard safeDirectory(directory) != nil, let manifest = readManifest(directory), manifest.kind == "download" else {
                throw error("暂存目录无法识别，请更换保存位置")
            }
            return (try lockFile(directory.appendingPathComponent(".lock")), manifest)
        }
        do {
            try sanitize(directory)
            if !resume { try removeMedia(directory) }
            return try Lease(directory: directory, descriptor: fd, manifest: manifest, resumed: containsMedia(directory))
        } catch { Darwin.close(fd); throw error }
    }

    static func beginWeb(destination: URL) throws -> Lease {
        let root = try prepareRoot(destination)
        let directory = root.appendingPathComponent("web-" + UUID().uuidString, isDirectory: true)
        let manifest = Manifest(owner: owner, kind: "web", updated: Date())
        let fd = try withIndex(root) {
            try createDirectoryAtomically(at: directory) { try writeManifest(manifest, $0) }
            return try lockFile(directory.appendingPathComponent(".lock"))
        }
        do { return try Lease(directory: directory, descriptor: fd, manifest: manifest, resumed: false) }
        catch { Darwin.close(fd); throw error }
    }

    static func hasPending(url: URL, destination: URL, quality: DownloadQuality, options: DownloadMediaOptions = .standard) -> Bool {
        let root = destination.appendingPathComponent(rootName, isDirectory: true)
        guard safeDirectory(root) != nil, readRootMarker(root) else { return false }
        let key = cacheKey(url: url, quality: quality, options: options)
        let directory = root.appendingPathComponent(key, isDirectory: true)
        guard safeDirectory(directory) != nil, readManifest(directory)?.kind == "download" else { return false }
        return containsMedia(directory)
    }

    static func discard(url: URL, destination: URL, quality: DownloadQuality) throws {
        try discard(url: url, destination: destination, quality: quality, options: .standard)
    }

    static func discard(url: URL, destination: URL, quality: DownloadQuality, options: DownloadMediaOptions) throws {
        guard hasPending(url: url, destination: destination, quality: quality, options: options) else { return }
        let lease = try acquire(url: url, destination: destination, quality: quality, options: options)
        defer { lease.close() }
        try lease.finish()
    }

    private static func cacheKey(url: URL, quality: DownloadQuality, options: DownloadMediaOptions) -> String {
        // Preserve pre-feature resumable downloads exactly; other products must never share bytes.
        let extra = options.cacheKey.isEmpty ? "" : "\n" + options.cacheKey
        return SHA256.hash(data: Data((url.absoluteString + "\n" + quality.cacheKey + extra).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Never delete unknown folders or a live lease. Recent interrupted tasks remain resumable.
    static func cleanup(destination: URL) {
        let root = destination.appendingPathComponent(rootName, isDirectory: true)
        guard safeDirectory(root) != nil, readRootMarker(root),
              let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for directory in entries {
            let name = directory.lastPathComponent
            guard !name.hasPrefix(".") || name.hasPrefix(".retired-") else { continue }
            let openLease: Lease? = try? withIndex(root, wait: false) {
                guard safeDirectory(directory) != nil, let manifest = readManifest(directory),
                      ["download", "web"].contains(manifest.kind) else { return nil }
                let fd = try lockFile(directory.appendingPathComponent(".lock"))
                do { return try Lease(directory: directory, descriptor: fd, manifest: manifest, resumed: false) }
                catch { Darwin.close(fd); throw error }
            }
            guard let lease = openLease else { continue }
            defer { lease.close() }
            if name.hasPrefix(".retired-") || lease.manifest.kind == "web" || Date().timeIntervalSince(lease.manifest.updated) > lifetime {
                try? lease.finish()
            } else {
                try? sanitize(directory)
                if !containsMedia(directory) { try? lease.finish() }
            }
        }
    }

    private static func prepareRoot(_ destination: URL) throws -> URL {
        let root = destination.appendingPathComponent(rootName, isDirectory: true)
        if !fm.fileExists(atPath: root.path) {
            try createDirectoryAtomically(at: root, allowExisting: true) { temp in
                try createFile(temp.appendingPathComponent("owner"), Data(owner.utf8))
            }
        }
        guard safeDirectory(root) != nil, readRootMarker(root) else { throw error("保存位置中的暂存目录不属于 VidKeep，请更换保存位置") }
        return root
    }

    private static func createDirectoryAtomically(at final: URL, allowExisting: Bool = false, initialize: (URL) throws -> Void) throws {
        let temp = final.deletingLastPathComponent().appendingPathComponent(".cunpian-setup-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        try initialize(temp)
        if renamex_np(temp.path, final.path, UInt32(RENAME_EXCL)) != 0, !(allowExisting && errno == EEXIST) {
            throw fileError("无法建立暂存目录")
        }
    }

    private static func withIndex<T>(_ root: URL, wait: Bool = true, _ body: () throws -> T) throws -> T {
        let fd = try lockFile(root.appendingPathComponent(".index.lock"), index: true, wait: wait)
        defer { Darwin.close(fd) }
        return try body()
    }

    private static func safeDirectory(_ url: URL) -> stat? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { return nil }
        return info
    }
    private static func safeData(_ url: URL, limit: Int = 16_384) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_size > 0, info.st_size <= Int64(limit) else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(info.st_size))
        let count = Darwin.read(fd, &buffer, buffer.count)
        return count == buffer.count ? Data(buffer) : nil
    }
    private static func readRootMarker(_ root: URL) -> Bool { safeData(root.appendingPathComponent("owner")) == Data(owner.utf8) }
    private static func readManifest(_ directory: URL) -> Manifest? {
        guard let data = safeData(directory.appendingPathComponent("task.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.owner == owner else { return nil }
        return manifest
    }
    private static func writeManifest(_ manifest: Manifest, _ directory: URL) throws {
        let temp = directory.appendingPathComponent(".manifest-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try createFile(temp, try JSONEncoder().encode(manifest))
        guard rename(temp.path, directory.appendingPathComponent("task.json").path) == 0 else { throw fileError("无法保存续传信息") }
    }
    private static func createFile(_ file: URL, _ data: Data) throws {
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw fileError("无法建立暂存记录") }
        defer { Darwin.close(fd) }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw fileError("无法写入暂存记录") }
                offset += n
            }
        }
    }
    private static func lockFile(_ file: URL, index: Bool = false, wait: Bool = false) throws -> Int32 {
        let fd = open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw fileError("无法锁定暂存任务") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else {
            Darwin.close(fd)
            throw error("暂存锁文件无法识别")
        }
        let deadline = ProcessInfo.processInfo.systemUptime + (wait ? 0.1 : 0)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            guard errno == EWOULDBLOCK else {
                let problem = fileError("无法锁定暂存任务")
                Darwin.close(fd)
                throw problem
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                Darwin.close(fd)
                throw error(index ? "保存目录的暂存索引正忙，请稍后重试" : "这个视频的暂存任务正在使用，请先完成或暂停另一项下载")
            }
            usleep(2_000)
        }
        return fd
    }
    private static func isMedia(_ file: URL) -> Bool {
        let name = file.lastPathComponent
        guard name.range(of: #"^media(?:\.[A-Za-z0-9_-]+)*\.(?:mp4|m4a|webm|mkv|mka|mov|ts|aac|opus|ogg|flv|avi|m4v|mp3|flac|wav|ac3|eac3|srt|vtt)(?:\.part)?(?:\.aria2|\.ytdl)?$"#, options: .regularExpression) != nil else { return false }
        var info = stat()
        return lstat(file.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_uid == getuid()
    }
    private static func containsMedia(_ directory: URL) -> Bool {
        ((try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []).contains {
            isMedia($0) && ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
        }
    }
    private static func sanitize(_ directory: URL) throws {
        for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if [".lock", "task.json"].contains(file.lastPathComponent) || isMedia(file) { continue }
            try fm.removeItem(at: file)
        }
    }
    private static func removeMedia(_ directory: URL) throws {
        for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where ![".lock", "task.json"].contains(file.lastPathComponent) {
            try fm.removeItem(at: file)
        }
    }
    private static func error(_ text: String) -> Error { NSError(domain: "Cunpian.DownloadTask", code: 1, userInfo: [NSLocalizedDescriptionKey: text + "。 "]) }
    private static func fileError(_ text: String) -> Error {
        let code = errno
        if code == ENOSPC || code == EDQUOT { return error("保存位置空间不足，请释放空间") }
        if [EACCES, EPERM, EROFS].contains(code) { return error("无法写入保存位置，请检查文件夹权限") }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: text + "：" + String(cString: strerror(code))])
    }
}
