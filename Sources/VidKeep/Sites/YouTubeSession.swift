import Foundation
import Darwin

enum DownloadPlatform: String, CaseIterable {
    case youtube, bilibili, douyin, tiktok, xiaohongshu, weibo, twitter, instagram, facebook, vimeo, tencent, youku, iqiyi

    var title: String {
        switch self {
        case .youtube: return "YouTube"
        case .bilibili: return "哔哩哔哩"
        case .douyin: return "抖音"
        case .tiktok: return "TikTok"
        case .xiaohongshu: return "小红书"
        case .weibo: return "微博"
        case .twitter: return "X"
        case .instagram: return "Instagram"
        case .facebook: return "Facebook"
        case .vimeo: return "Vimeo"
        case .tencent: return "腾讯视频"
        case .youku: return "优酷"
        case .iqiyi: return "爱奇艺"
        }
    }

    /// Only cookies within these independent services may be sent to the downloader.
    fileprivate var cookieDomains: [String] {
        switch self {
        case .youtube: return ["youtube.com"]
        case .bilibili: return ["bilibili.com"]
        case .douyin: return ["douyin.com"]
        case .tiktok: return ["tiktok.com"]
        case .xiaohongshu: return ["xiaohongshu.com"]
        case .weibo: return ["weibo.com", "weibo.cn"]
        case .twitter: return ["x.com", "twitter.com"]
        case .instagram: return ["instagram.com"]
        case .facebook: return ["facebook.com"]
        case .vimeo: return ["vimeo.com"]
        case .tencent: return ["v.qq.com", "video.qq.com"]
        case .youku: return ["youku.com"]
        case .iqiyi: return ["iqiyi.com", "iq.com"]
        }
    }

    /// These share hosts can start navigation. The user completes the connection on the platform itself.
    private var shortHosts: [String] {
        switch self {
        case .youtube: return ["youtu.be"]
        case .bilibili: return ["b23.tv"]
        case .douyin: return ["v.douyin.com"]
        case .tiktok: return ["vm.tiktok.com", "vt.tiktok.com"]
        case .xiaohongshu: return ["xhslink.com", "www.xhslink.com"]
        case .instagram: return ["instagr.am"]
        case .facebook: return ["fb.watch"]
        default: return []
        }
    }

    var homeURL: URL {
        let host: String
        switch self {
        case .tencent: host = "v.qq.com"
        case .twitter: host = "x.com"
        case .vimeo: host = "vimeo.com"
        case .weibo: host = "weibo.com"
        default: host = "www." + cookieDomains[0]
        }
        return URL(string: "https://" + host + "/")!
    }

    static func secureHost(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased(), validHost(host) else { return nil }
        return host
    }

    fileprivate static func validHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" && label.utf8.allSatisfy {
                (97...122).contains($0) || (48...57).contains($0) || $0 == 45
            }
        }
    }

    fileprivate func owns(_ host: String) -> Bool {
        !shortHosts.contains(host) && cookieDomains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func forURL(_ url: URL) -> DownloadPlatform? {
        guard let host = secureHost(url) else { return nil }
        return allCases.first { $0.owns(host) || $0.shortHosts.contains(host) }
    }

    func isPlatformPage(_ url: URL) -> Bool { Self.secureHost(url).map(owns) ?? false }

    /// Third-party identity providers may be visited during interactive login only. Their cookies
    /// remain in this platform's isolated WebKit store and are never exported for another site.
    func allowsNavigation(to url: URL) -> Bool {
        guard let host = Self.secureHost(url) else { return false }
        if owns(host) || shortHosts.contains(host) { return true }
        let providers: [String]
        switch self {
        case .youtube: providers = ["accounts.google.com", "myaccount.google.com"]
        case .weibo: providers = ["login.sina.com.cn", "passport.sina.com.cn"]
        case .youku: providers = ["login.taobao.com", "passport.alibaba.com"]
        case .bilibili, .douyin, .xiaohongshu, .tencent, .iqiyi:
            providers = ["open.weixin.qq.com", "graph.qq.com", "xui.ptlogin2.qq.com", "ssl.ptlogin2.qq.com"]
        case .tiktok, .vimeo, .twitter, .instagram, .facebook:
            providers = ["accounts.google.com", "appleid.apple.com", "account.apple.com", "www.facebook.com", "accountscenter.facebook.com"]
        }
        return providers.contains(host)
    }

    func entryURL(video: URL?) -> URL {
        let original = video.flatMap { Self.forURL($0) == self ? $0 : nil } ?? homeURL
        guard self == .youtube else { return original }
        let returnURL = youtubeLoginReturnURL(original)
        var entry = URLComponents(string: "https://accounts.google.com/ServiceLogin")!
        entry.queryItems = [URLQueryItem(name: "service", value: "youtube"), URLQueryItem(name: "continue", value: returnURL.absoluteString)]
        return entry.url!
    }

    /// Google rejects youtu.be as a ServiceLogin return address, even though it is a
    /// valid download URL. Normalize only this login return address, not the job URL.
    private func youtubeLoginReturnURL(_ original: URL) -> URL {
        guard Self.secureHost(original) == "youtu.be" else { return original }
        let parts = original.path.split(separator: "/")
        guard parts.count == 1, original.path == "/" + String(parts[0]), parts[0].utf8.count == 11,
              parts[0].utf8.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0)
                      || (48...57).contains($0) || $0 == 45 || $0 == 95
              }) else { return homeURL }
        var target = URLComponents(string: "https://www.youtube.com/watch")!
        let playbackNames: Set<String> = ["t", "start", "list", "index"]
        let playback = URLComponents(url: original, resolvingAgainstBaseURL: false)?.queryItems?
            .filter { playbackNames.contains($0.name) } ?? []
        target.queryItems = [URLQueryItem(name: "v", value: String(parts[0]))] + playback
        return target.url!
    }
}

/// Keeps the credential file private and busy until its downloader exits.
final class SessionLease {
    let url: URL
    private let lock = NSLock()
    private var lockFD: Int32

    fileprivate init(url: URL, lockFD: Int32) {
        self.url = url
        self.lockFD = lockFD
    }

    /// Borrowed only during spawn. A surviving downloader keeps the same flock after the app exits.
    var childLockFD: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return lockFD
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard lockFD >= 0 else { return }
        PlatformSession.removeSessionDirectory(url.deletingLastPathComponent())
        Darwin.close(lockFD)
        lockFD = -1
    }

    deinit { close() }
}

enum PlatformSession {
    private static let directoryPrefix = "local.cunpian.session-"

    private static let leasePrefix = directoryPrefix + "v2-"
    private static let lockName = "session.lock"

    fileprivate static func removeSessionDirectory(_ directory: URL) {
        // Delete only the two files that this app owns. Never recurse into a user directory.
        guard unlink(directory.appendingPathComponent("session.txt").path) == 0 || errno == ENOENT else { return }
        unlink(directory.appendingPathComponent(lockName).path)
        rmdir(directory.path)
    }

    static func removeExpiredFiles() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix(directoryPrefix) else { continue }
            var metadata = stat()
            guard lstat(entry.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR,
                  metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0 else { continue }
            if name.hasPrefix(leasePrefix) {
                guard UUID(uuidString: String(name.dropFirst(leasePrefix.count))) != nil else { continue }
                let lockURL = entry.appendingPathComponent(lockName)
                // The creator acquires this lock atomically when creating its file, before writing cookies.
                let fd = open(lockURL.path, O_RDONLY | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { continue }
                var lockMetadata = stat()
                if fstat(fd, &lockMetadata) == 0, lockMetadata.st_mode & S_IFMT == S_IFREG,
                   lockMetadata.st_uid == getuid() { removeSessionDirectory(entry) }
                Darwin.close(fd)
            } else {
                let fields = name.dropFirst(directoryPrefix.count).split(separator: "-", maxSplits: 1)
                guard fields.count == 2, let pid = Int32(fields[0]), pid > 0,
                      UUID(uuidString: String(fields[1])) != nil else { continue }
                if legacyOwnerHasExited(pid, directoryCreated: metadata.st_birthtimespec) {
                    removeSessionDirectory(entry)
                }
            }
        }
    }

    private static func legacyOwnerHasExited(_ pid: Int32, directoryCreated: timespec) -> Bool {
        if kill(pid, 0) < 0 { return errno == ESRCH }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              directoryCreated.tv_sec > 0 else { return false }
        let birthSeconds = UInt64(directoryCreated.tv_sec)
        let birthMicros = UInt64(directoryCreated.tv_nsec / 1000)
        return info.pbi_start_tvsec > birthSeconds
            || (info.pbi_start_tvsec == birthSeconds && info.pbi_start_tvusec > birthMicros)
    }

    static func temporaryFile(for cookies: [HTTPCookie], platform: DownloadPlatform) throws -> SessionLease {
        let name = leasePrefix + UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let lockURL = dir.appendingPathComponent(lockName)
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_EXCL | O_EXLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            rmdir(dir.path)
            throw DownloadFailure.message("无法为当前登录建立临时下载会话。")
        }
        let lease = SessionLease(url: dir.appendingPathComponent("session.txt"), lockFD: fd)
        do { try write(cookies, to: lease.url, platform: platform) }
        catch { lease.close(); throw error }
        return lease
    }

    static func filtered(_ cookies: [HTTPCookie], for platform: DownloadPlatform) -> [HTTPCookie] {
        cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            let host = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            let validDomain = DownloadPlatform.validHost(host) && platform.owns(host)
            let validFields = [domain, cookie.path, cookie.name, cookie.value].allSatisfy {
                $0.rangeOfCharacter(from: .controlCharacters) == nil
            }
            return validDomain && validFields && cookie.path.hasPrefix("/") && !cookie.name.isEmpty
                && (cookie.expiresDate.map { $0 > Date() } ?? true)
        }
    }

    static func write(_ cookies: [HTTPCookie], to url: URL, platform: DownloadPlatform) throws {
        let lines = filtered(cookies, for: platform).map { cookie in
            let domain = (cookie.isHTTPOnly ? "#HttpOnly_" : "") + cookie.domain
            let expiry = cookie.expiresDate.map { String(Int64(min($0.timeIntervalSince1970, 253_402_300_799))) } ?? "0"
            return [domain, cookie.domain.hasPrefix(".") ? "TRUE" : "FALSE", cookie.path,
                    "TRUE", expiry, cookie.name, cookie.value].joined(separator: "\t")
        }
        let data = Data(("# Netscape HTTP Cookie File\n" + lines.joined(separator: "\n") + "\n").utf8)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw DownloadFailure.message("无法为当前登录建立临时下载会话。") }
        defer { close(fd) }
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw DownloadFailure.message("无法建立临时下载会话。") }
                offset += count
            }
        }
    }
}

// Compatibility for older application and test call sites using YouTube-specific semantics.
enum YouTubeSession {
    static func removeExpiredFiles() { PlatformSession.removeExpiredFiles() }
    static func accepts(_ url: URL) -> Bool { DownloadPlatform.forURL(url) == .youtube }
    static func filtered(_ cookies: [HTTPCookie]) -> [HTTPCookie] { PlatformSession.filtered(cookies, for: .youtube) }
    static func temporaryFile(for cookies: [HTTPCookie]) throws -> SessionLease { try PlatformSession.temporaryFile(for: cookies, platform: .youtube) }
    static func write(_ cookies: [HTTPCookie], to url: URL) throws { try PlatformSession.write(cookies, to: url, platform: .youtube) }
    static func hasSignIn(_ cookies: [HTTPCookie]) -> Bool {
        let names: Set<String> = ["SID", "SAPISID", "__Secure-1PSID", "__Secure-3PSID"]
        return filtered(cookies).contains { names.contains($0.name) && !$0.value.isEmpty }
    }
}
