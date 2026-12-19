import Foundation
import Darwin

/// Private task inputs only. Cookies, request headers and extraction results never enter this file.
protocol DownloadQueueArchiving: AnyObject {
    func load() throws -> [DownloadQueueArchive.Entry]
    func save(_ entries: [DownloadQueueArchive.Entry]) throws
}

final class DownloadQueueArchive: DownloadQueueArchiving {
    enum SavedState: String, Codable { case paused, failed, needsLogin }
    struct Entry: Codable, Equatable {
        let id: UUID
        let url: URL
        let destination: URL
        let quality: String
        let options: DownloadMediaOptions
        let title: String
        let state: SavedState
    }
    private struct Document: Codable {
        let version: Int
        let entries: [Entry]
    }
    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        init(_ value: stat) {
            device = value.st_dev; inode = value.st_ino; size = value.st_size
            modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanoseconds = value.st_mtimespec.tv_nsec
        }
    }
    private struct ArchiveError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static let maximumEntries = 1_000
    static let maximumBytes = 4 * 1_024 * 1_024
    private let directory: URL
    private let filename = "PendingDownloads-v1.json"
    private var directoryFD: Int32 = -1
    private var lockFD: Int32 = -1
    private var directoryIdentity: Identity?
    private var expectedFile: Identity?
    private var hasLoaded = false

    /// Creating this object does not touch disk. Production opts in explicitly at application launch.
    static func applicationArchive() -> DownloadQueueArchive {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return DownloadQueueArchive(directory: support.appendingPathComponent("local.cunpian.Downloader", isDirectory: true))
    }

    // Keep the physical path. standardizedFileURL can turn an existing /private/tmp
    // directory into /tmp, which the no-symlink walk must reject on the next launch.
    init(directory: URL) { self.directory = directory.standardized }
    deinit {
        if lockFD >= 0 { Darwin.close(lockFD) }
        if directoryFD >= 0 { Darwin.close(directoryFD) }
    }

    func load() throws -> [Entry] {
        guard !hasLoaded else { throw ArchiveError("任务记录已读取，请重新打开应用后再试。") }
        try openDirectory()
        guard let bytes = try readFile() else { hasLoaded = true; return [] }
        let document: Document
        do { document = try JSONDecoder().decode(Document.self, from: bytes) }
        catch { throw ArchiveError("无法读取保存的任务，原记录已保留。本次新增任务暂不能自动保存。") }
        guard document.version == 1 else {
            throw ArchiveError("保存的任务来自其他版本，原记录已保留。本次新增任务暂不能自动保存。")
        }
        try Self.validate(document.entries)
        hasLoaded = true
        return document.entries
    }

    func save(_ entries: [Entry]) throws {
        guard hasLoaded else { throw ArchiveError("任务记录尚未成功读取，已停止写入以保护原记录。") }
        try Self.validate(entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(Document(version: 1, entries: entries))
        guard bytes.count <= Self.maximumBytes else {
            throw ArchiveError("任务记录超过 4 MB，暂时无法保存；请先完成或移除部分任务。")
        }
        try validateDirectory()
        guard try fileIdentity() == expectedFile else {
            throw ArchiveError("任务记录被其他程序改动，原记录已保留。请重新打开 VidKeep 后再试。")
        }
        let temporary = ".pending-" + UUID().uuidString
        let fd = openat(directoryFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ArchiveError("无法创建任务记录，请检查本机存储空间和访问权限。") }
        defer { Darwin.close(fd); unlinkat(directoryFD, temporary, 0) }
        // The exact owner-only mode is independent of the process's umask.
        guard fchmod(fd, 0o600) == 0 else { throw ArchiveError("无法保护任务记录的访问权限，已停止保存。") }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { throw ArchiveError("任务记录写入失败，原记录仍保留。请检查本机存储空间。") }
                offset += written
            }
        }
        guard fsync(fd) == 0 else { throw ArchiveError("任务记录未能写入磁盘，原记录仍保留。") }
        // Recheck after the temporary write, before the only replacement operation.
        try validateDirectory()
        guard try fileIdentity() == expectedFile else {
            throw ArchiveError("任务记录在保存时被其他程序改动，已保留原记录。")
        }
        guard renameat(directoryFD, temporary, directoryFD, filename) == 0 else {
            throw ArchiveError("无法更新任务记录，原记录仍保留。")
        }
        expectedFile = try fileIdentity()
        guard fsync(directoryFD) == 0 else {
            throw ArchiveError("任务记录已写入，但磁盘尚未确认保存。请稍后重试。")
        }
    }

    private static func validate(_ entries: [Entry]) throws {
        guard entries.count <= maximumEntries else {
            throw ArchiveError("自动保存最多支持 1000 个未完成任务，请先完成或移除部分任务。")
        }
        var ids = Set<UUID>()
        var tasks = Set<String>()
        for entry in entries {
            guard ids.insert(entry.id).inserted,
                  entry.url.absoluteString.utf8.count <= 32_768,
                  ["http", "https"].contains(entry.url.scheme?.lowercased() ?? ""),
                  entry.url.host?.isEmpty == false, entry.url.user == nil, entry.url.password == nil,
                  entry.destination.isFileURL,
                  entry.destination.host == nil || entry.destination.host == "" || entry.destination.host == "localhost",
                  entry.destination.user == nil, entry.destination.password == nil,
                  entry.destination.query == nil, entry.destination.fragment == nil,
                  entry.destination.path.hasPrefix("/"), entry.destination.path.utf8.count <= 32_768,
                  entry.destination.standardizedFileURL.path == entry.destination.path,
                  DownloadQuality(rawValue: entry.quality) != nil,
                  entry.title.utf8.count <= 4_096,
                  entry.options == entry.options.normalized else {
                throw ArchiveError("保存的任务包含无法识别的内容，原记录已保留；本次新增任务暂不能自动保存。")
            }
            do { try entry.options.validate() }
            catch { throw ArchiveError("保存的任务下载选项无效，原记录已保留；本次新增任务暂不能自动保存。") }
            let identity = entry.url.absoluteString + "\n" + entry.destination.path + "\n" + entry.quality + "\n" + entry.options.cacheKey
            guard tasks.insert(identity).inserted else {
                throw ArchiveError("保存的任务存在重复记录，原记录已保留；本次新增任务暂不能自动保存。")
            }
        }
    }

    private func openDirectory() throws {
        guard directoryFD < 0, directory.isFileURL, directory.path.hasPrefix("/"),
              directory.lastPathComponent != "/" else { throw ArchiveError("任务记录位置无效，已停止自动保存。") }
        // Walk from the filesystem root using directory descriptors. No path component may
        // redirect this private archive through a symbolic link, including its parent folders.
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ArchiveError("无法访问本机任务记录位置。") }
        for component in directory.pathComponents.dropFirst() {
            var next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0, errno == ENOENT {
                if mkdirat(fd, component, 0o700) == 0 || errno == EEXIST {
                    next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
            }
            guard next >= 0 else {
                Darwin.close(fd)
                throw ArchiveError("无法安全访问本机任务记录文件夹，原文件未改动。")
            }
            Darwin.close(fd)
            fd = next
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            Darwin.close(fd)
            throw ArchiveError("任务记录文件夹权限不安全，已停止自动保存；原文件未改动。")
        }
        directoryFD = fd
        directoryIdentity = Identity(info)
        let lock = openat(fd, ".pending.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw ArchiveError("无法锁定任务记录，原文件未改动。") }
        var lockInfo = stat()
        guard fstat(lock, &lockInfo) == 0, lockInfo.st_mode & S_IFMT == S_IFREG,
              lockInfo.st_uid == getuid(), lockInfo.st_nlink == 1, lockInfo.st_mode & 0o077 == 0,
              flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(lock)
            throw ArchiveError("任务记录正被另一个 VidKeep 使用或权限异常，已停止自动保存。")
        }
        lockFD = lock
    }

    private func validateDirectory() throws {
        var current = stat()
        guard directoryFD >= 0, lockFD >= 0, let identity = directoryIdentity,
              lstat(directory.path, &current) == 0, current.st_mode & S_IFMT == S_IFDIR,
              current.st_uid == getuid(), current.st_mode & 0o077 == 0,
              current.st_dev == identity.device, current.st_ino == identity.inode else {
            throw ArchiveError("任务记录文件夹已变动，已停止写入以保护原文件。")
        }
    }

    private func fileIdentity() throws -> Identity? {
        var info = stat()
        if fstatat(directoryFD, filename, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw ArchiveError("无法检查已有任务记录，原文件未改动。")
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
              info.st_mode & 0o077 == 0, info.st_size >= 0, info.st_size <= Self.maximumBytes else {
            throw ArchiveError("已有任务记录的类型、权限或大小异常，原文件已保留。")
        }
        return Identity(info)
    }

    private func readFile() throws -> Data? {
        try validateDirectory()
        guard let identity = try fileIdentity() else { expectedFile = nil; return nil }
        let fd = openat(directoryFD, filename, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ArchiveError("无法打开保存的任务，原记录已保留。") }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, Identity(info) == identity, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0 else {
            throw ArchiveError("任务记录在读取时被改动，已停止读取以保护文件。")
        }
        var bytes = Data(count: Int(info.st_size))
        try bytes.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.read(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw ArchiveError("保存的任务未能完整读取，原文件已保留。") }
                offset += count
            }
        }
        guard try fileIdentity() == identity else { throw ArchiveError("任务记录在读取时被改动，原文件已保留。") }
        expectedFile = identity
        return bytes
    }
}
