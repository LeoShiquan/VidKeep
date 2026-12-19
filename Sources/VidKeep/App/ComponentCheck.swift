import Foundation
import Darwin

enum ComponentCheck {
    static func run(completion: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            var lines = ["下载组件检查"]
            var installedYTDLP: String?
            for name in ["yt-dlp", "ffmpeg", "ffprobe", "deno", "aria2c"] {
                guard let path = MediaTools.path(name) else {
                    lines.append("\(name)：未安装" + (name == "aria2c" ? "（可选加速）" : (name == "deno" ? "（部分网站需要）" : "（下载必需）")))
                    continue
                }
                let label = MediaTools.bundledDirectory.map { path.hasPrefix($0 + "/") } == true ? "内置" : "外部"
                let version = versionLine(path: path, argument: ["ffmpeg", "ffprobe"].contains(name) ? "-version" : "--version")
                lines.append("\(name)（\(label)）：\(version ?? "无法读取版本，请检查组件是否损坏")")
                if name == "yt-dlp" { installedYTDLP = version }
            }
            let local = lines
            let installed = installedYTDLP
            checkLatestYTDLP { latest in
                var report = local
                if let latest, let installed {
                    report.append(latest == installed ? "yt-dlp 与官方最新稳定版一致。" : "官方最新稳定版：\(latest)。当前版本不同，如使用内置组件请更新 VidKeep 完整版。")
                } else { report.append("未能确认官方最新版本；本机组件检查已完成。") }
                report.append("本次仅检查版本，没有安装或更新组件。")
                DispatchQueue.main.async { completion(report.joined(separator: "\n")) }
            }
        }
    }

    private static func versionLine(path: String, argument: String) -> String? {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return nil }
        defer { close(fds[0]); if fds[1] >= 0 { close(fds[1]) } }
        let flags = fcntl(fds[0], F_GETFL)
        guard flags >= 0, fcntl(fds[0], F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, fds[1], STDERR_FILENO) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else { return nil }
        var argv = [strdup(path), strdup(argument), nil]
        defer { for entry in argv { free(entry) } }
        var pid: pid_t = 0
        guard argv[0] != nil, argv[1] != nil,
              posix_spawn(&pid, path, &actions, &attributes, &argv, environ) == 0 else { return nil }
        close(fds[1]); fds[1] = -1

        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let maxBytes = 16_384
        func readChunk() -> Int {
            let count = Darwin.read(fds[0], &buffer, buffer.count)
            if count > 0 && bytes.count < maxBytes { bytes.append(contentsOf: buffer.prefix(min(count, maxBytes - bytes.count))) }
            return count
        }
        let deadline = DispatchTime.now() + .seconds(15)
        var exited = false
        while DispatchTime.now() < deadline {
            let count = readChunk()
            // Observe exit without reaping. The group ID stays reserved until we have stopped its helpers.
            var info = siginfo_t()
            let result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
            if result < 0 {
                if errno == EINTR { continue }
                if errno == ECHILD { return nil }
                break
            }
            if info.si_pid == pid { exited = true; break }
            if count > 0 { continue }
            var pollFD = pollfd(fd: count == 0 ? -1 : fds[0], events: Int16(POLLIN), revents: 0)
            _ = poll(&pollFD, 1, 25)
        }
        // These are version commands. Once their parent exits, background descendants have no work left.
        Darwin.kill(-pid, SIGKILL)
        var status: Int32 = 0
        var waited: pid_t
        repeat { waited = waitpid(pid, &status, 0) } while waited < 0 && errno == EINTR
        guard exited, waited == pid, status == 0 else { return nil }
        while bytes.count < maxBytes && readChunk() > 0 { }
        let first = String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.isEmpty ? nil : String(first.prefix(180))
    }

    private static func checkLatestYTDLP(_ completion: @escaping (String?) -> Void) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest")!)
        request.setValue("Cunpian-Component-Check", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request) { data, response, _ in
            defer { session.finishTasksAndInvalidate() }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let data, data.count < 500_000,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  tag.range(of: #"^\d{4}\.\d{2}\.\d{2}(?:\.\d+)?$"#, options: .regularExpression) != nil else { completion(nil); return }
            completion(tag)
        }.resume()
    }
}
