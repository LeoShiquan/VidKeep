import Foundation

private func hlsError(_ text: String) -> DownloadFailure { .message(text) }

struct YoukuVODPlaylist {
    struct Segment {
        let url: URL
        let duration: Double
        let discontinuity: Bool
    }
    let segments: [Segment]
    static let mediaHost = "vali-ugc.cp31.ott.cibntv.net"

    static func secureSegment(_ input: URL) -> URL? {
        guard input.host?.lowercased() == mediaHost, input.user == nil, input.password == nil,
              input.fragment == nil, !input.path.isEmpty, input.path != "/",
              var parts = URLComponents(url: input, resolvingAgainstBaseURL: false) else { return nil }
        switch parts.scheme?.lowercased() {
        case "https" where parts.port == nil || parts.port == 443: return input
        case "http" where parts.port == nil || parts.port == 80:
            parts.scheme = "https"
            parts.port = nil
            return parts.url
        default: return nil
        }
    }

    init(data: Data, responseURL: URL, expectedDuration: Double) throws {
        guard responseURL.scheme?.lowercased() == "https", responseURL.host?.lowercased() == "pl-ali.youku.com",
              responseURL.port == nil || responseURL.port == 443, responseURL.user == nil, responseURL.password == nil,
              expectedDuration.isFinite, expectedDuration > 0 else { throw hlsError("优酷播放清单的来源或节目时长无法核实。") }
        guard !data.isEmpty, data.count <= 2_097_152, let text = String(data: data, encoding: .utf8) else {
            throw hlsError("优酷播放清单过大或格式无效。")
        }
        var lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard lines.first == "#EXTM3U" else { throw hlsError("收到的文件不是优酷 HLS 播放清单。") }
        lines.removeFirst()
        var output = [Segment](), pending: Double?, discontinuity = false, ended = false
        for line in lines {
            if line == "#EXT-X-ENDLIST", !ended, pending == nil {
                ended = true
                continue
            }
            guard !ended else { throw hlsError("优酷清单在结束标记后仍有内容。") }
            if line.hasPrefix("#EXTINF:") {
                let number = line.dropFirst(8).prefix(while: { $0 != "," })
                guard pending == nil, let seconds = Double(number), seconds.isFinite, seconds > 0 else {
                    throw hlsError("优酷分段时长无效。")
                }
                pending = seconds
            } else if line == "#EXT-X-DISCONTINUITY" {
                discontinuity = true
            } else if line.hasPrefix("#") {
                let tag = line.prefix(while: { $0 != ":" })
                switch tag {
                case "#EXT-X-KEY", "#EXT-X-SESSION-KEY":
                    throw hlsError("优酷播放清单包含加密标记，无法保存为普通 MP4。")
                case "#EXT-X-PLAYLIST-TYPE":
                    guard line == "#EXT-X-PLAYLIST-TYPE:VOD" else { throw hlsError("优酷当前没有提供完整的点播清单。") }
                case "#EXT-X-TARGETDURATION", "#EXT-X-VERSION", "#EXT-X-MEDIA-SEQUENCE", "#EXT-X-DISCONTINUITY-SEQUENCE",
                     "#EXT-X-PROGRAM-DATE-TIME", "#EXT-X-INDEPENDENT-SEGMENTS": break
                default:
                    if tag.hasPrefix("#EXT") { throw hlsError("该优酷清单含尚未支持的分段、音轨或播放方式。") }
                }
            } else {
                guard let duration = pending, output.count < 100_000, let raw = URL(string: line, relativeTo: responseURL)?.absoluteURL,
                      let url = Self.secureSegment(raw) else { throw hlsError("优酷提供了无法核实来源的分段地址。") }
                output.append(Segment(url: url, duration: duration, discontinuity: discontinuity))
                pending = nil
                discontinuity = false
            }
        }
        guard ended, !output.isEmpty, pending == nil, !discontinuity else { throw hlsError("优酷没有提供带结束标记的完整点播视频。") }
        let total = output.reduce(0) { $0 + $1.duration }
        guard total.isFinite, abs(total - expectedDuration) <= min(2, max(0.5, expectedDuration * 0.005)) else {
            throw hlsError("优酷分段总时长与节目时长不符，无法保存完整视频。")
        }
        segments = output
    }

    func name(_ index: Int) -> String { "segment-\(index).ts" }

    var localManifest: Data {
        let maxDuration = segments.map { $0.duration }.max() ?? 1
        let rounded = String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), ceil(maxDuration))
        var lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:\(rounded)", "#EXT-X-PLAYLIST-TYPE:VOD"]
        for (i, segment) in segments.enumerated() {
            if segment.discontinuity { lines.append("#EXT-X-DISCONTINUITY") }
            lines.append("#EXTINF:\(segment.duration),")
            lines.append(name(i))
        }
        lines.append("#EXT-X-ENDLIST")
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }
}

/// A one-shot job. All session state and filesystem writes use the same serial queue.
/// The caller owns the staging lease until completion is delivered on the main queue.
final class YoukuPublicHLS: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.cunpian.youku.hls")
    private let engine = DownloadEngine()
    private var session: URLSession?
    private var tasks = [Int: Int]()
    private var stored = Set<Int>()
    private var next = 0
    private var started = false
    private var assembling = false
    private var stopping: Error?
    private var workspace: URL?
    private var playlist: YoukuVODPlaylist?
    private var duration = 0.0
    private var audio = false
    private var update: ((DownloadUpdate) -> Void)?
    private var completion: ((Result<URL, Error>) -> Void)?

    func start(manifestFile: URL, responseURL: URL, staging: URL, expectedDuration: Double, expectsAudio: Bool,
               onUpdate: @escaping (DownloadUpdate) -> Void, completion: @escaping (Result<URL, Error>) -> Void) {
        queue.async {
            guard !self.started else {
                DispatchQueue.main.async { completion(.failure(hlsError("此优酷下载已开始。"))) }
                return
            }
            self.started = true
            self.update = onUpdate
            self.completion = completion
            if let error = self.stopping { self.finish(.failure(error)); return }
            do {
                let info = try manifestFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard staging.isFileURL, manifestFile.isFileURL,
                      manifestFile.deletingLastPathComponent().standardizedFileURL.path == staging.standardizedFileURL.path,
                      info.isRegularFile == true, info.isSymbolicLink == false,
                      let size = info.fileSize, (1...2_097_152).contains(size) else { throw hlsError("优酷播放清单文件无效。") }
                let parsed = try YoukuVODPlaylist(data: Data(contentsOf: manifestFile), responseURL: responseURL, expectedDuration: expectedDuration)
                let directory = staging.appendingPathComponent("youku-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
                try parsed.localManifest.write(to: directory.appendingPathComponent("local.m3u8"), options: .withoutOverwriting)
                self.workspace = directory
                self.playlist = parsed
                self.duration = expectedDuration
                self.audio = expectsAudio
                let config = URLSessionConfiguration.ephemeral
                config.httpCookieStorage = nil
                config.httpShouldSetCookies = false
                config.urlCredentialStorage = nil
                config.urlCache = nil
                config.requestCachePolicy = .reloadIgnoringLocalCacheData
                config.httpMaximumConnectionsPerHost = 4
                config.timeoutIntervalForRequest = 30
                let delegates = OperationQueue()
                delegates.maxConcurrentOperationCount = 1
                delegates.underlyingQueue = self.queue
                self.session = URLSession(configuration: config, delegate: self, delegateQueue: delegates)
                self.emit(.status("正在下载优酷公开的 \(parsed.segments.count) 个视频分段…"))
                self.schedule()
            } catch {
                self.finish(.failure((error as? DownloadFailure) ?? hlsError("无法读取优酷清单或建立分段暂存目录。")))
            }
        }
    }

    func cancel() { queue.async { self.stop(DownloadFailure.cancelled) } }

    private func emit(_ value: DownloadUpdate) {
        guard let update else { return }
        DispatchQueue.main.async { update(value) }
    }

    private func stop(_ error: Error) {
        guard stopping == nil else { return }
        stopping = error
        session?.invalidateAndCancel()
        if assembling { engine.cancel() }
    }

    private func schedule() {
        guard stopping == nil, let session, let playlist else { return }
        while tasks.count < 4 && next < playlist.segments.count {
            var request = URLRequest(url: playlist.segments[next].url)
            request.httpShouldHandleCookies = false
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let task = session.downloadTask(with: request)
            tasks[task.taskIdentifier] = next
            next += 1
            task.resume()
        }
        if tasks.isEmpty { session.finishTasksAndInvalidate() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard stopping == nil, let url = request.url, url.scheme?.lowercased() == "https",
              YoukuVODPlaylist.secureSegment(url) != nil else {
            completionHandler(nil)
            stop(hlsError("优酷分段跳转到了未经确认的来源。"))
            return
        }
        var clean = URLRequest(url: url)
        clean.httpShouldHandleCookies = false
        clean.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        completionHandler(clean)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard stopping == nil, let i = tasks[downloadTask.taskIdentifier], let playlist, let workspace else { return }
        guard let http = downloadTask.response as? HTTPURLResponse, let url = http.url, url.scheme?.lowercased() == "https",
              YoukuVODPlaylist.secureSegment(url) != nil else { stop(hlsError("优酷分段响应来源无效。")); return }
        guard [200, 206].contains(http.statusCode) else { stop(hlsError("优酷分段未返回视频数据（HTTP \(http.statusCode)）。")); return }
        let mime = http.mimeType?.lowercased() ?? ""
        let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
        guard ["video/mp2t", "video/mpeg", "video/mp4", "application/octet-stream", "application/mp2t"].contains(mime),
              encoding == nil || encoding == "identity", http.expectedContentLength > 0,
              let size = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              Int64(size) == http.expectedContentLength else { stop(hlsError("优酷分段的格式或接收字节数不完整。")); return }
        if http.statusCode == 206, http.value(forHTTPHeaderField: "Content-Range")?.lowercased() != "bytes 0-\(size-1)/\(size)" {
            stop(hlsError("优酷只返回了部分视频分段。")); return
        }
        do {
            try FileManager.default.moveItem(at: location, to: workspace.appendingPathComponent(playlist.name(i)))
            stored.insert(i)
        } catch { stop(hlsError("无法保存优酷视频分段，请检查磁盘空间及保存位置。")) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let i = tasks.removeValue(forKey: task.taskIdentifier), stopping == nil, let playlist else { return }
        if let error {
            let reason = (error as NSError).code
            stop(reason == NSURLErrorTimedOut ? hlsError("优酷分段连接超时。") : hlsError("优酷分段连接中断（\(reason)）。"))
            return
        }
        guard stored.contains(i) else { stop(hlsError("优酷分段缺失。")); return }
        emit(.progress(Double(stored.count) / Double(playlist.segments.count), "正在下载优酷分段 · \(stored.count)/\(playlist.segments.count)"))
        schedule()
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        self.session = nil
        if let stopping { finish(.failure(stopping)); return }
        guard error == nil, let playlist, stored.count == playlist.segments.count, let workspace else {
            finish(.failure(hlsError("优酷视频分段未全部接收。"))); return
        }
        assembling = true
        engine.assembleLocalHLS(playlist: workspace.appendingPathComponent("local.m3u8"), expectedDuration: duration,
                                expectsAudio: audio, onUpdate: { [weak self] value in
            self?.queue.async { [weak self] in
                guard let self, self.stopping == nil else { return }
                self.emit(value)
            }
        }, completion: { result in
            self.queue.async {
                self.assembling = false
                if let stopping = self.stopping { self.finish(.failure(stopping)) }
                else { self.finish(result) }
            }
        })
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let callback = completion else { return }
        completion = nil
        update = nil
        playlist = nil
        DispatchQueue.main.async { callback(result) }
    }
}
