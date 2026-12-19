import Foundation
import Darwin
import CFNetwork

struct PlaylistEntry: Identifiable {
    let id: UUID
    let index: Int
    let title: String
    let url: URL

    init(id: UUID = UUID(), index: Int, title: String, url: URL) {
        self.id = id; self.index = index; self.title = title; self.url = url
    }
}

struct PlaylistResult {
    let title: String
    let entries: [PlaylistEntry]
    let truncated: Bool
    let skippedCount: Int

    init(title: String, entries: [PlaylistEntry], truncated: Bool, skippedCount: Int = 0) {
        self.title = title; self.entries = entries; self.truncated = truncated; self.skippedCount = skippedCount
    }
}

enum PlaylistFailure: LocalizedError {
    case cancelled, timedOut, tooLarge, invalidURL, invalidResult, empty, requiresLogin
    case componentUnavailable, processFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .cancelled: return "已取消读取播放列表。"
        case .timedOut: return "读取播放列表超时，请检查网络后重试。"
        case .tooLarge: return "播放列表信息过大，请使用较小的列表或分别添加视频。"
        case .invalidURL: return "请输入完整的 http 或 https 播放列表地址。"
        case .invalidResult: return "未能识别播放列表信息，请确认这是网站的完整列表链接。"
        case .empty: return "列表中没有可加入的公开视频链接。请在网站确认列表内容，必要时先登录。"
        case .requiresLogin: return "网站要求登录后才能读取这个列表。请先在「网站登录」连接对应网站，再重新添加。"
        case .componentUnavailable: return "找不到播放列表读取组件 yt-dlp。"
        case .processFailed(let code): return "未能读取播放列表，请检查链接、网络及网站访问权限（程序退出码 \(code)）。"
        }
    }
}

/// A bounded, cancellable metadata request. Never downloads a playlist implicitly.
final class PlaylistLoader {
    static let entryLimit = 500
    static let maximumJSONBytes = 8 * 1024 * 1024
    private let lock = NSLock()
    private var current: Request?
    private let programPath: String?
    private let timeout: TimeInterval

    init(programPath: String? = nil, timeout: TimeInterval = 120) {
        self.programPath = programPath
        self.timeout = max(0.05, timeout)
    }

    func load(url: URL, cookies: [HTTPCookie], completion: @escaping (Result<PlaylistResult, Error>) -> Void) {
        let request = Request()
        lock.lock()
        let previous = current
        current = request
        lock.unlock()
        previous?.cancel()
        DispatchQueue.global(qos: .userInitiated).async { [weak self, request] in
            guard let self else { return }
            let result = Result { try self.read(url: url, cookies: cookies, request: request) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let accepted = self.current === request
                if accepted { self.current = nil }
                self.lock.unlock()
                if accepted { completion(result) }
            }
        }
    }

    /// Cancellation is terminal for that request: no stale completion may add jobs later.
    func cancel() {
        lock.lock(); let request = current; current = nil; lock.unlock()
        request?.cancel()
    }

    deinit { current?.cancel() }

    static func looksLikePlaylist(_ url: URL) -> Bool {
        guard validURL(url) else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if items.contains(where: { $0.name.lowercased() == "list" && $0.value?.isEmpty == false }) { return true }
        let parts = Set(url.path.lowercased().split(separator: "/").map(String.init))
        return !parts.isDisjoint(with: ["playlist", "playlists", "sets", "album", "albums", "collection", "collections"])
    }

    private static func validURL(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host?.isEmpty == false
            && url.user == nil && url.password == nil
    }

    static func parse(_ data: Data, source: URL) throws -> PlaylistResult {
        guard data.count <= maximumJSONBytes else { throw PlaylistFailure.tooLarge }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PlaylistFailure.invalidResult }
        let raw: [Any]
        if let entries = root["entries"] as? [Any] { raw = entries }
        else if ["playlist", "multi_video"].contains(root["_type"] as? String ?? "") { throw PlaylistFailure.empty }
        else { raw = [root] }
        // Generic multi-video pages share one webpage_url; each entry's URL names its own media.
        let generic = (root["extractor"] as? String)?.lowercased() == "generic"
            || (root["extractor_key"] as? String)?.lowercased() == "generic"
        var results: [PlaylistEntry] = [], seen = Set<URL>(), skipped = 0
        for (offset, value) in raw.prefix(entryLimit).enumerated() {
            guard let entry = value as? [String: Any], let url = entryURL(entry, source: source, preferDirect: generic), seen.insert(url).inserted else {
                skipped += 1; continue
            }
            let suppliedIndex = (entry["playlist_index"] as? NSNumber)?.intValue
            let index = suppliedIndex.flatMap { $0 > 0 ? $0 : nil } ?? offset + 1
            let title = cleanTitle(entry["title"] as? String, fallback: "第 \(index) 项")
            results.append(PlaylistEntry(index: index, title: title, url: url))
        }
        guard !results.isEmpty else { throw PlaylistFailure.empty }
        let declaredCount = [root["playlist_count"], root["n_entries"]].compactMap { ($0 as? NSNumber)?.intValue }.max() ?? 0
        return PlaylistResult(title: cleanTitle(root["title"] as? String, fallback: "播放列表"), entries: results,
                              truncated: raw.count > entryLimit || declaredCount > entryLimit, skippedCount: skipped)
    }

    private static func cleanTitle(_ text: String?, fallback: String) -> String {
        let cleaned = (text ?? "").components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : String(cleaned.prefix(300))
    }

    private static func entryURL(_ entry: [String: Any], source: URL, preferDirect: Bool) -> URL? {
        var result: URL?
        let fields = preferDirect ? ["url", "webpage_url", "original_url"] : ["webpage_url", "url", "original_url"]
        for field in fields {
            if let text = entry[field] as? String, let url = URL(string: text), validURL(url) { result = url; break }
        }
        if result == nil {
            let youtube = DownloadPlatform.forURL(source) == .youtube || (entry["ie_key"] as? String)?.lowercased() == "youtube"
            let identifier = entry["id"] as? String ?? entry["url"] as? String ?? ""
            if youtube, identifier.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil {
                var parts = URLComponents(string: "https://www.youtube.com/watch")!
                parts.queryItems = [URLQueryItem(name: "v", value: identifier)]
                result = parts.url
            }
        }
        guard let result else { return nil }
        if DownloadPlatform.forURL(result) == .youtube,
           let parts = URLComponents(url: result, resolvingAgainstBaseURL: false),
           result.host?.lowercased() == "youtu.be" || parts.queryItems?.contains(where: { $0.name == "v" && $0.value?.isEmpty == false }) == true {
            var canonical = parts
            canonical.queryItems = parts.queryItems?.filter { !["list", "index", "start_radio"].contains($0.name) }
            return canonical.url ?? result
        }
        return result
    }

    private func read(url: URL, cookies: [HTTPCookie], request: Request) throws -> PlaylistResult {
        guard Self.validURL(url) else { throw PlaylistFailure.invalidURL }
        guard let program = programPath ?? MediaTools.path("yt-dlp") else { throw PlaylistFailure.componentUnavailable }
        var arguments = ["--ignore-config", "--no-plugin-dirs", "--no-update", "--no-cache-dir", "--flat-playlist",
                         "--yes-playlist", "--playlist-end", String(Self.entryLimit + 1), "--lazy-playlist",
                         "--dump-single-json", "--skip-download", "--no-warnings", "--no-colors", "--socket-timeout", "25",
                         "--retries", "2", "--extractor-retries", "2"]
        if let plugins = Bundle.main.resourceURL?.appendingPathComponent("plugins"), FileManager.default.fileExists(atPath: plugins.path) {
            arguments += ["--plugin-dirs", plugins.path]
        }
        if let deno = MediaTools.path("deno") { arguments += ["--js-runtimes", "deno:" + deno] }
        if let proxy = existingProxy(for: url) { arguments += ["--proxy", proxy] }
        let session: SessionLease?
        if let platform = DownloadPlatform.forURL(url) {
            let allowed = PlatformSession.filtered(cookies, for: platform)
            session = allowed.isEmpty ? nil : try PlatformSession.temporaryFile(for: allowed, platform: platform)
        } else { session = nil }
        defer { session?.close() }
        if let session { arguments += ["--cookies", session.url.path] }
        arguments += ["--", url.absoluteString]
        let data = try request.run(program: program, arguments: arguments, directories: MediaTools.directories,
                                   inherit: session.map { [$0.childLockFD] } ?? [], timeout: timeout)
        return try Self.parse(data, source: url)
    }

    private func existingProxy(for url: URL) -> String? {
        let env = ProcessInfo.processInfo.environment
        for key in ["https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"] {
            if let value = env[key], !value.isEmpty { return value }
        }
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]],
              let first = proxies.first, let type = first[kCFProxyTypeKey as String] as? String,
              [kCFProxyTypeHTTP as String, kCFProxyTypeHTTPS as String].contains(type),
              let host = first[kCFProxyHostNameKey as String] as? String,
              let port = first[kCFProxyPortNumberKey as String] as? Int else { return nil }
        var parts = URLComponents(); parts.scheme = "http"; parts.host = host; parts.port = port
        return parts.string
    }

    private final class Request {
        private let lock = NSLock()
        private var stopped = false
        private var group: pid_t = 0

        func cancel() {
            lock.lock(); stopped = true
            if group > 0 { Darwin.kill(-group, SIGKILL) }
            lock.unlock()
        }

        private var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

        func run(program: String, arguments: [String], directories: [String], inherit: [Int32], timeout: TimeInterval) throws -> Data {
            var output: [Int32] = [-1, -1], errors: [Int32] = [-1, -1]
            guard pipe(&output) == 0 else { throw PlaylistFailure.processFailed(errno) }
            defer { for fd in output where fd >= 0 { Darwin.close(fd) } }
            guard pipe(&errors) == 0 else { throw PlaylistFailure.processFailed(errno) }
            defer { for fd in errors where fd >= 0 { Darwin.close(fd) } }
            for fd in [output[0], errors[0]] {
                let flags = fcntl(fd, F_GETFL)
                guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw PlaylistFailure.processFailed(errno) }
            }
            var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
            guard posix_spawn_file_actions_init(&actions) == 0 else { throw PlaylistFailure.processFailed(errno) }
            defer { posix_spawn_file_actions_destroy(&actions) }
            guard posix_spawnattr_init(&attributes) == 0 else { throw PlaylistFailure.processFailed(errno) }
            defer { posix_spawnattr_destroy(&attributes) }
            var operations = [
                posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0),
                posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO),
                posix_spawn_file_actions_adddup2(&actions, errors[1], STDERR_FILENO),
                posix_spawnattr_setpgroup(&attributes, 0),
                posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
            ]
            for fd in output + errors { operations.append(posix_spawn_file_actions_addclose(&actions, fd)) }
            for fd in inherit {
                guard fd >= 0 else { throw PlaylistFailure.cancelled }
                operations.append(posix_spawn_file_actions_addinherit_np(&actions, fd))
            }
            guard operations.allSatisfy({ $0 == 0 }) else { throw PlaylistFailure.processFailed(operations.first { $0 != 0 }!) }
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = (directories + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
            env["PYTHONIOENCODING"] = "utf-8"
            env["PYTHONDONTWRITEBYTECODE"] = "1" // Keep the signed plugin directory read-only.
            var argv = ([program] + arguments).map { strdup($0) } + [nil]
            var envp = env.map { strdup($0.key + "=" + $0.value) } + [nil]
            defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
            var pid: pid_t = 0
            lock.lock()
            if stopped { lock.unlock(); throw PlaylistFailure.cancelled }
            let launch = posix_spawn(&pid, program, &actions, &attributes, &argv, &envp)
            if launch == 0 { group = pid }
            lock.unlock()
            guard launch == 0 else { throw PlaylistFailure.processFailed(launch) }
            Darwin.close(output[1]); output[1] = -1
            Darwin.close(errors[1]); errors[1] = -1

            var data = Data(), diagnostics = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
            let start = ProcessInfo.processInfo.systemUptime
            var failure: PlaylistFailure?, exitObserved = false
            func drain(_ fd: Int32, stderr: Bool) {
                for _ in 0..<16 {
                    let count = Darwin.read(fd, &buffer, buffer.count)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { return }
                    if stderr {
                        diagnostics.append(contentsOf: buffer.prefix(count))
                        if diagnostics.count > 65_536 { diagnostics.removeFirst(diagnostics.count - 65_536) }
                    } else {
                        if data.count + count > PlaylistLoader.maximumJSONBytes { failure = .tooLarge; return }
                        data.append(contentsOf: buffer.prefix(count))
                    }
                    if cancelled { return }
                }
            }
            while failure == nil {
                if cancelled { failure = .cancelled; break }
                if ProcessInfo.processInfo.systemUptime - start > timeout { failure = .timedOut; break }
                drain(output[0], stderr: false); drain(errors[0], stderr: true)
                var info = siginfo_t()
                let waited = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
                if waited < 0 && errno != EINTR { failure = .processFailed(errno); break }
                if waited == 0 && info.si_pid == pid { exitObserved = true; break }
                var polls = [pollfd(fd: output[0], events: Int16(POLLIN), revents: 0),
                             pollfd(fd: errors[0], events: Int16(POLLIN), revents: 0)]
                _ = poll(&polls, nfds_t(polls.count), 25)
            }
            // Keep the leader PID reserved until its entire group is stopped and reaped.
            lock.lock()
            Darwin.kill(-pid, SIGKILL)
            var status: Int32 = 0, waited: pid_t
            repeat { waited = waitpid(pid, &status, 0) } while waited < 0 && errno == EINTR
            group = 0
            let wasCancelled = stopped
            lock.unlock()
            if wasCancelled { throw PlaylistFailure.cancelled }
            if let failure { throw failure }
            guard exitObserved, waited == pid else { throw PlaylistFailure.processFailed(errno) }
            drain(output[0], stderr: false); drain(errors[0], stderr: true)
            if let failure { throw failure }
            let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            guard code == 0 else {
                let text = String(decoding: diagnostics, as: UTF8.self).lowercased()
                if ["sign in", "sign-in", "log in", "login required", "authentication required", "cookies are required", "private playlist"].contains(where: text.contains) {
                    throw PlaylistFailure.requiresLogin
                }
                throw PlaylistFailure.processFailed(code)
            }
            return data
        }
    }
}
