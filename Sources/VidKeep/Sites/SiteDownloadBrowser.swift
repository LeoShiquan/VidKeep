import AppKit
import WebKit

private final class YoukuBrowserSave {
    let original: URL
    let videoID: String
    let id = UUID()
    var expectedDuration: Double?
    var expectsAudio = false
    var mediaURL: URL?
    var manifestURL: URL?
    var filename: String

    init(original: URL, videoID: String) {
        self.original = original
        self.videoID = videoID
        filename = "优酷-" + videoID + ".mp4"
    }

    func accepts(_ url: URL?) -> Bool {
        guard let mediaURL, let url, YoukuPlayerInspection.acceptsMediaURL(url) else { return false }
        if mediaURL.scheme == "https" { return url.scheme == "https" }
        return url.scheme == "http" && url.host?.lowercased() == mediaURL.host?.lowercased() && url.port == mediaURL.port
    }
}

/// Uses WebKit's ordinary navigation and download delegates. The website handles its own sign-in.
final class SiteDownloadBrowser: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, NSWindowDelegate {
    private let sessions: WebsiteSessions
    init(sessions: WebsiteSessions = .shared) {
        self.sessions = sessions
        super.init()
    }
    private var window: NSWindow?
    private var webView: WKWebView?
    private var websiteScope: String?
    private weak var connectedStore: WKWebsiteDataStore?
    private let location = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let savePlayer = NSButton(title: "保存正在播放的视频", target: nil, action: nil)
    private let saveVimeo = NSButton(title: "下载官网公开版本", target: nil, action: nil)
    private let back = NSButton(title: "返回", target: nil, action: nil)
    private let showFile = NSButton(title: "在 Finder 中显示", target: nil, action: nil)
    private var locationObserver: NSKeyValueObservation?
    private var progressObserver: NSKeyValueObservation?
    private var destination: URL?
    private var activeDownload: WKDownload?
    private var webTask: DownloadTaskStore.Lease?
    private var validator: DownloadEngine?
    private var hlsWorker: YoukuPublicHLS?
    private var outputName: String?
    private var expectedBytes: Int64?
    private var finishedURL: URL?
    private var dismissConfirmation: (() -> Void)?
    private var stopping = Set<ObjectIdentifier>()
    private var quitWaiters: [() -> Void] = []
    private var originalPage: URL?
    private var expectedVideoID: String?
    private var openingNavigation: WKNavigation?
    private var responsePolicy: String?
    private var playerSave: DouyinPlayerSave?
    private var vimeoSave: VimeoDownloadMenu?
    private var youkuSave: YoukuBrowserSave?
    private var pendingStarts = Set<UUID>()
    var onSaved: ((URL) -> Void)?
    var onSavedFromPage: ((URL, URL) -> Void)?

    func open(url: URL, destination: URL, dataStore: WKWebsiteDataStore? = nil) {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host != nil, url.user == nil, url.password == nil else { return }
        if isDownloading { window?.orderFront(nil); return }
        let platform = DownloadPlatform.forURL(url)
        let scope = platform?.rawValue ?? "host:" + (url.host?.lowercased() ?? "")
        let shared: WKWebsiteDataStore?
        if let platform, let dataStore, sessions.isApproved(dataStore, for: platform) {
            shared = dataStore
        } else {
            shared = nil
        }
        if window != nil, websiteScope != scope || connectedStore !== shared { window?.close() }
        if window == nil {
            websiteScope = scope
            connectedStore = shared
            makeWindow(dataStore: shared)
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        originalPage = url
        expectedVideoID = DouyinPlayerSave.videoID(url)
        responsePolicy = nil
        self.destination = destination
        finishedURL = nil
        showFile.isHidden = true
        if shared != nil, let platform {
            status.stringValue = "正在使用 VidKeep 已连接的\(platform.title)网页会话。"
        } else {
            status.stringValue = "网页使用临时会话，关闭窗口后结束。"
        }
        openingNavigation = webView?.load(URLRequest(url: VimeoDownloadMenu.viewingURL(for: url)))
        refreshPlayerButton()
    }

    func clearSession(for platform: DownloadPlatform) {
        guard !isDownloading, websiteScope == platform.rawValue else { return }
        window?.close()
    }

    private func makeWindow(dataStore: WKWebsiteDataStore?) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore ?? .nonPersistent()
        config.userContentController.addUserScript(DouyinPlayerSave.protectedVideoObserver)
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 640),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "网页下载 · VidKeep"
        w.minSize = NSSize(width: 520, height: 360)
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        location.lineBreakMode = .byTruncatingMiddle
        location.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        location.isSelectable = true
        back.target = self
        back.action = #selector(goBack)
        back.bezelStyle = .rounded
        back.isEnabled = false
        showFile.target = self
        showFile.action = #selector(revealFile)
        showFile.bezelStyle = .rounded
        showFile.isHidden = true
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        savePlayer.target = self
        savePlayer.action = #selector(saveCurrentPlayer)
        savePlayer.bezelStyle = .rounded
        savePlayer.toolTip = "保存网页当前播放的画质"
        savePlayer.isHidden = true
        saveVimeo.target = self
        saveVimeo.action = #selector(saveOfficialVimeo)
        saveVimeo.bezelStyle = .rounded
        saveVimeo.toolTip = "保存作者在 Vimeo 下载菜单中开放的最高画质"
        saveVimeo.isHidden = true
        let top = NSStackView(views: [back, location])
        let bottom = NSStackView(views: [status, savePlayer, saveVimeo, showFile])
        for row in [top, bottom] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 12
            row.translatesAutoresizingMaskIntoConstraints = false
        }
        guard let root = w.contentView else { return }
        for view in [top, web, bottom] { root.addSubview(view) }
        web.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14), top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            top.topAnchor.constraint(equalTo: root.topAnchor), top.heightAnchor.constraint(equalToConstant: 42),
            web.topAnchor.constraint(equalTo: top.bottomAnchor), web.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: root.trailingAnchor), web.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            bottom.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14), bottom.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor), bottom.heightAnchor.constraint(equalToConstant: 37)
        ])
        location.stringValue = ""
        window = w
        webView = web
        locationObserver = web.observe(\.url, options: [.new]) { [weak self] view, _ in
            guard let url = view.url, let scheme = url.scheme, let host = url.host else { return }
            self?.refreshPlayerButton()
            self?.location.stringValue = scheme + "://" + host + (url.port.map { ":\($0)" } ?? "")
        }
    }

    private func refreshPlayerButton() {
        let youkuID = YoukuPlayerInspection.videoID(originalPage)
        let youkuEligible = youkuID != nil && youkuID == YoukuPlayerInspection.videoID(webView?.url)
        let eligible = youkuEligible || (expectedVideoID != nil && DouyinPlayerSave.videoID(webView?.url) == expectedVideoID)
        savePlayer.isHidden = !eligible
        savePlayer.isEnabled = eligible && !isDownloading
        savePlayer.toolTip = youkuEligible ? "检查优酷为当前正片提供的完整视频文件" : "保存网页当前播放的画质"
        let vimeoID = VimeoDownloadMenu.videoID(originalPage)
        let vimeoEligible = vimeoID != nil && vimeoID == VimeoDownloadMenu.videoID(webView?.url)
        saveVimeo.isHidden = !vimeoEligible
        saveVimeo.isEnabled = vimeoEligible && !isDownloading
    }

    @objc private func saveOfficialVimeo() {
        guard !isDownloading, let web = webView, let original = originalPage,
              let videoID = VimeoDownloadMenu.videoID(original), VimeoDownloadMenu.videoID(web.url) == videoID else { return }
        let save = VimeoDownloadMenu(original: original, videoID: videoID)
        vimeoSave = save
        refreshPlayerButton()
        status.stringValue = "正在查看作者开放的 Vimeo 下载版本…"
        inspectVimeo(save, in: web)
    }

    private func inspectVimeo(_ save: VimeoDownloadMenu, in web: WKWebView) {
        guard vimeoSave === save, webView === web else { return }
        save.select(in: web) { [weak self, weak web] selection in
            guard let self, let web, self.vimeoSave === save, self.webView === web else { return }
            switch selection {
            case .wait:
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak web] in
                    if let web { self?.inspectVimeo(save, in: web) }
                }
            case .failure(let message):
                self.vimeoSave = nil
                self.refreshPlayerButton()
                self.status.stringValue = message
            case .request(let request):
                self.status.stringValue = "正在下载" + save.qualityDescription + "版本…"
                self.beginPageDownload(request, in: web, id: save.id)
            }
        }
    }

    @objc private func saveCurrentPlayer() {
        guard !isDownloading, let web = webView, let original = originalPage else { return }
        if let videoID = YoukuPlayerInspection.videoID(original), YoukuPlayerInspection.videoID(web.url) == videoID {
            inspectYouku(YoukuBrowserSave(original: original, videoID: videoID), in: web)
            return
        }
        guard let videoID = expectedVideoID, DouyinPlayerSave.videoID(web.url) == videoID else { return }
        let save = DouyinPlayerSave(original: original, videoID: videoID)
        playerSave = save
        refreshPlayerButton()
        status.stringValue = "正在读取网页当前播放的视频…"
        web.evaluateJavaScript(DouyinPlayerSave.inspect, in: nil, in: .defaultClient) { [weak self, weak web] result in
            guard let self, let web, self.webView === web, self.playerSave === save else { return }
            guard case .success(let snapshot) = result, let data = snapshot as? [String: Any],
                  let request = save.request(from: data, currentPage: web.url, responsePolicy: self.responsePolicy) else {
                self.playerSave = nil
                self.refreshPlayerButton()
                self.status.stringValue = "请先播放原链接中的视频。此功能仅支持网页直接提供的视频文件。"
                return
            }
            self.beginPageDownload(request, in: web, id: save.id)
        }
    }

    private func inspectYouku(_ save: YoukuBrowserSave, in web: WKWebView) {
        youkuSave = save
        refreshPlayerButton()
        status.stringValue = "正在检查优酷正片的编号、时长和文件来源…"
        web.evaluateJavaScript(YoukuPlayerInspection.inspect, in: nil, in: .defaultClient) { [weak self, weak web] result in
            guard let self, let web, self.webView === web, self.youkuSave === save else { return }
            guard case .success(let raw) = result, let info = raw as? [String: Any] else {
                self.youkuSave = nil
                self.refreshPlayerButton()
                self.status.stringValue = "无法读取当前优酷播放器。请确认正片已开始播放。"
                return
            }
            switch YoukuPlayerInspection.decision(info, currentPage: web.url, expectedVideoID: save.videoID,
                                                 responsePolicy: self.responsePolicy) {
            case .unavailable(let message):
                self.youkuSave = nil
                self.refreshPlayerButton()
                self.status.stringValue = message
            case .available(let request, let duration, let audio, let title):
                save.expectedDuration = duration
                save.expectsAudio = audio
                save.mediaURL = request.url
                // Keep the resulting filename inside the filesystem's byte limit even for multibyte titles.
                var stem = ""
                for character in title {
                    guard stem.utf8.count + String(character).utf8.count <= 180 else { break }
                    stem.append(character)
                }
                if !stem.isEmpty, !stem.hasPrefix(".") { save.filename = stem + ".mp4" }
                self.beginPageDownload(request, in: web, id: save.id)
            }
        }
    }

    private func beginPageDownload(_ request: URLRequest, in web: WKWebView, id: UUID) {
        pendingStarts.insert(id)
        web.startDownload(using: request) { [weak self, weak web] download in
            guard let self else { download.cancel { _ in }; return }
            let sameSource = self.playerSave.map { $0.id == id && DouyinPlayerSave.videoID(web?.url) == $0.videoID }
                ?? self.vimeoSave.map { $0.id == id && VimeoDownloadMenu.videoID(web?.url) == $0.videoID }
                ?? self.youkuSave.map { $0.id == id && YoukuPlayerInspection.videoID(web?.url) == $0.videoID } ?? false
            guard let web, self.webView === web, sameSource, self.quitWaiters.isEmpty else {
                if self.playerSave?.id == id { self.playerSave = nil }
                if self.vimeoSave?.id == id { self.vimeoSave = nil }
                if self.youkuSave?.id == id { self.youkuSave = nil }
                download.cancel { [weak self] _ in
                    self?.pendingStarts.remove(id)
                    self?.refreshPlayerButton()
                    self?.notifyIfIdle()
                }
                return
            }
            self.pendingStarts.remove(id)
            self.activeDownload = download
            download.delegate = self
        }
    }

    @objc private func goBack() { webView?.goBack() }
    @objc private func revealFile() {
        if let url = finishedURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private func allowsSharedNavigation(to url: URL, media: Bool = true) -> Bool {
        guard connectedStore != nil else { return true }
        guard let scope = websiteScope, let platform = DownloadPlatform(rawValue: scope),
              DownloadPlatform.secureHost(url) != nil else { return false }
        if DownloadPlatform.forURL(url) == platform { return true }
        guard media else { return false }
        switch platform {
        case .vimeo: return VimeoDownloadMenu.acceptsMediaURL(url)
        case .douyin: return DouyinPlayerSave.acceptsMediaURL(url)
        case .youku: return YoukuPlayerInspection.acceptsMediaURL(url)
        default: return false
        }
    }

    private func explainSharedNavigation() {
        status.stringValue = "已阻止此会话跳转到其他网站。需要重新登录时，请使用 VidKeep 的「登录网站」窗口。"
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard self.webView === webView else { return }
        if expectedVideoID == nil, let originalPage, DouyinPlayerSave.isShortLink(originalPage),
           navigation === openingNavigation { expectedVideoID = DouyinPlayerSave.videoID(webView.url) }
        refreshPlayerButton()
        if !isDownloading, !savePlayer.isHidden {
            status.stringValue = "播放原视频后，可以保存网页当前画质。"
        } else if !isDownloading, !saveVimeo.isHidden {
            status.stringValue = "可保存作者在 Vimeo 官网开放的最高画质。"
        }
        back.isEnabled = webView.canGoBack
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard self.webView === webView else { return }
        let problem = error as NSError
        guard problem.code != NSURLErrorCancelled,
              !(problem.domain == "WebKitErrorDomain" && problem.code == 102) else { return }
        status.stringValue = "无法打开网页。请检查网络或返回上页。"
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard self.webView === webView else { decisionHandler(.cancel); return }
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        guard ["http", "https", "about", "blob"].contains(scheme ?? "") else { decisionHandler(.cancel); return }
        if connectedStore != nil, navigationAction.targetFrame?.isMainFrame != false,
           navigationAction.request.url.map({ allowsSharedNavigation(to: $0) }) != true {
            explainSharedNavigation(); decisionHandler(.cancel); return
        }
        decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard self.webView === webView else { decisionHandler(.cancel); return }
        let response = navigationResponse.response
        if navigationResponse.isForMainFrame {
            responsePolicy = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Referrer-Policy")
        }
        let attachment = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        let directVideo = navigationResponse.isForMainFrame && (response.mimeType?.lowercased().hasPrefix("video/") == true)
        if connectedStore != nil, navigationResponse.isForMainFrame,
           response.url.map({ allowsSharedNavigation(to: $0, media: attachment || directVideo) }) != true {
            explainSharedNavigation(); decisionHandler(.cancel); return
        }
        decisionHandler(attachment || directVideo ? .download : .allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard self.webView === webView else { return nil }
        if connectedStore != nil, navigationAction.request.url.map({ allowsSharedNavigation(to: $0) }) != true {
            explainSharedNavigation(); return nil
        }
        if navigationAction.targetFrame == nil, let scheme = navigationAction.request.url?.scheme?.lowercased(),
           ["http", "https"].contains(scheme) { webView.load(navigationAction.request) }
        return nil
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, decisionHandler: @escaping (WKDownload.RedirectPolicy) -> Void) {
        guard connectedStore == nil || request.url.map({ allowsSharedNavigation(to: $0) }) == true else {
            explainSharedNavigation(); decisionHandler(.cancel); return
        }
        let allowed = activeDownload !== download ||
            ((playerSave == nil || DouyinPlayerSave.acceptsMediaURL(request.url)) &&
             (vimeoSave == nil || VimeoDownloadMenu.acceptsMediaURL(request.url)) &&
             (youkuSave?.accepts(request.url) ?? true))
        decisionHandler(allowed ? .allow : .cancel)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let player = activeDownload === download ? playerSave : nil
        let vimeo = activeDownload === download ? vimeoSave : nil
        let youku = activeDownload === download ? youkuSave : nil
        let isPlayerFile = player != nil || vimeo != nil || youku != nil
        guard let source = download.webView, source === webView,
              (isPlayerFile || (activeDownload == nil && playerSave == nil && vimeoSave == nil && youkuSave == nil)), quitWaiters.isEmpty,
              let folder = destination, let win = window else { completionHandler(nil); return }
        func reject(_ message: String) {
            if isPlayerFile { clearTask() }
            status.stringValue = message
            completionHandler(nil)
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            reject("网站未返回视频文件（HTTP \(http.statusCode)）。")
            return
        }
        if let http = response as? HTTPURLResponse, http.statusCode == 206 {
            let range = http.value(forHTTPHeaderField: "Content-Range") ?? ""
            let parts = range.components(separatedBy: "/")
            guard parts.count == 2, let total = Int64(parts[1]), total > 0,
                  parts[0].lowercased() == "bytes 0-\(total - 1)" else {
                reject("网站仅返回了部分视频。请使用网页上的完整文件下载链接。")
                return
            }
        }
        if player != nil {
            let mime = response.mimeType?.lowercased() ?? ""
            guard DouyinPlayerSave.acceptsMediaURL(response.url), mime.hasPrefix("video/") || mime == "application/octet-stream" else {
                reject("网站没有提供可下载的视频文件。")
                return
            }
        }
        if let vimeo {
            let mime = response.mimeType?.lowercased() ?? ""
            guard VimeoDownloadMenu.acceptsMediaURL(response.url), vimeo.expectedDuration != nil,
                  ["video/mp4", "application/mp4", "application/octet-stream"].contains(mime),
                  (suggestedFilename as NSString).pathExtension.lowercased() == "mp4" else {
                reject("Vimeo 提供的最高画质未返回可验证的 MP4 文件。")
                return
            }
        }
        if let youku {
            let mime = response.mimeType?.lowercased() ?? ""
            let encoding = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
            let hls = ["application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl"].contains(mime)
            guard youku.accepts(response.url), let duration = youku.expectedDuration, duration.isFinite, duration > 0,
                  hls || ["video/mp4", "application/mp4", "application/octet-stream"].contains(mime),
                  (hls ? response.expectedContentLength <= 2_097_152 : response.expectedContentLength > 0),
                  encoding == nil || encoding == "identity" || (hls && encoding == "gzip") else {
                reject("优酷没有提供可核对大小和时长的完整 MP4 文件。")
                return
            }
            if hls {
                guard response.url?.scheme == "https", response.url?.host?.lowercased() == "pl-ali.youku.com" else {
                    reject("此优酷分段清单的来源尚未验证。"); return
                }
                youku.manifestURL = response.url
            }
        }
        let vimeoName = vimeo.map { "Vimeo-\($0.videoID)（\($0.qualityDescription)）.mp4" }
        let name = player?.filename ?? vimeoName ?? youku?.filename ?? (suggestedFilename as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        let allowed = ["mp4", "m4v", "mov", "webm", "mkv", "avi", "mpg", "mpeg", "ts"]
        guard !name.hasPrefix("."), !name.contains(":"), !name.contains("\\"), allowed.contains(ext),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            reject("这个链接没有提供可保存的视频文件。")
            return
        }
        activeDownload = download
        refreshPlayerButton()
        var answered = false
        func answerDestination(_ url: URL?) {
            guard !answered else { return }
            answered = true
            completionHandler(url)
        }
        func beginSaving() {
            let task: DownloadTaskStore.Lease
            do { task = try DownloadTaskStore.beginWeb(destination: folder) }
            catch {
                self.clearTask()
                self.status.stringValue = "无法创建下载文件。请检查保存位置。"
                answerDestination(nil)
                return
            }
            self.webTask = task
            self.outputName = name
            let encoding = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
            self.expectedBytes = (encoding == nil || encoding == "identity") && response.expectedContentLength >= 0
                ? response.expectedContentLength : nil
            self.finishedURL = nil
            self.showFile.isHidden = true
            self.status.stringValue = "正在保存 " + name
            self.progressObserver = download.progress.observe(\.completedUnitCount, options: [.new]) { [weak self] value, _ in
                if youku?.manifestURL != nil && value.completedUnitCount > 2_097_152 {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.activeDownload === download, self.hlsWorker == nil else { return }
                        self.cancelForQuit()
                        self.status.stringValue = "优酷播放清单过大，已停止保存。"
                    }
                    return
                }
                let fraction = value.fractionCompleted
                guard fraction.isFinite, (0...1).contains(fraction), value.totalUnitCount > 0 else { return }
                DispatchQueue.main.async { [weak self] in
                    guard self?.activeDownload === download, self?.validator == nil else { return }
                    self?.status.stringValue = "正在保存 · \(Int(fraction * 100))%"
                }
            }
            answerDestination(task.directory.appendingPathComponent("download." + (youku?.manifestURL != nil ? "m3u8" : ext)))
        }
        if isPlayerFile {
            beginSaving()
            return
        }
        let confirm = NSAlert()
        confirm.messageText = "将视频保存到「\(folder.lastPathComponent)」？"
        confirm.informativeText = name
        confirm.addButton(withTitle: "保存")
        confirm.addButton(withTitle: "取消")
        dismissConfirmation = { [weak win] in
            answerDestination(nil)
            if win?.attachedSheet === confirm.window { win?.endSheet(confirm.window, returnCode: .alertSecondButtonReturn) }
        }
        confirm.beginSheetModal(for: win) { [weak self] answer in
            guard let self, self.activeDownload === download else { answerDestination(nil); return }
            self.dismissConfirmation = nil
            guard answer == .alertFirstButtonReturn else { self.clearTask(); answerDestination(nil); return }
            beginSaving()
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard activeDownload === download, validator == nil, hlsWorker == nil, let task = webTask,
              let name = outputName, let folder = destination else { return }
        progressObserver = nil
        let file = task.directory.appendingPathComponent("download." + (youkuSave?.manifestURL != nil ? "m3u8" : (name as NSString).pathExtension.lowercased()))
        if let expectedBytes,
           (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) != expectedBytes {
            clearTask()
            try? task.finish()
            status.stringValue = "收到的文件大小与网站声明不符，请重新下载。"
            return
        }
        if let youku = youkuSave, let manifest = youku.manifestURL, let duration = youku.expectedDuration {
            let worker = YoukuPublicHLS()
            hlsWorker = worker
            do { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
            catch {
                clearTask(); try? task.finish()
                status.stringValue = "无法准备优酷播放清单。请检查保存位置。"
                return
            }
            worker.start(manifestFile: file, responseURL: manifest, staging: task.directory,
                         expectedDuration: duration, expectsAudio: youku.expectsAudio, onUpdate: { [weak self, weak worker] update in
                guard let self, let worker, self.hlsWorker === worker else { return }
                switch update {
                case .metadata: break
                case .status(let message), .waiting(let message), .progress(_, let message): self.status.stringValue = message
                }
            }, completion: { [weak self, weak worker] result in
                guard let self, let worker, self.hlsWorker === worker, self.activeDownload === download else {
                    try? task.finish(); self?.finishedStopping(download); return
                }
                var saved: URL?
                switch result {
                case .success(let file): saved = self.publish(file, named: name, to: folder)
                case .failure(let error): self.status.stringValue = error.localizedDescription
                }
                try? task.finish()
                self.clearTask()
                if let saved { self.onSaved?(saved); self.onSavedFromPage?(youku.original, saved) }
            })
            return
        }
        let check = DownloadEngine()
        validator = check
        status.stringValue = "正在检查视频能否完整播放…"
        let player = playerSave
        let vimeo = vimeoSave
        let youku = youkuSave
        check.validateWebsiteFile(url: file, expectedDuration: player?.expectedDuration ?? vimeo?.expectedDuration ?? youku?.expectedDuration,
                                  requiresMP4: player != nil || vimeo != nil || youku != nil,
                                  expectsAudio: player?.expectsAudio ?? youku?.expectsAudio ?? false, onUpdate: { [weak self, weak check] update in
            guard let self, let check, self.validator === check else { return }
            switch update {
            case .metadata: break
            case .status(let message), .waiting(let message), .progress(_, let message): self.status.stringValue = message
            }
        }, completion: { [weak self, weak check] result in
            guard let self, let check, self.validator === check, self.activeDownload === download else {
                try? task.finish()
                self?.finishedStopping(download)
                return
            }
            var saved: URL?
            switch result {
            case .success(let verified): saved = self.publish(verified, named: name, to: folder)
            case .failure(let error): self.status.stringValue = error.localizedDescription
            }
            try? task.finish()
            self.clearTask()
            if let saved {
                self.onSaved?(saved)
                if let original = player?.original ?? vimeo?.original ?? youku?.original { self.onSavedFromPage?(original, saved) }
            }
        })
    }

    private func publish(_ file: URL, named name: String, to folder: URL) -> URL? {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        do {
            for n in 1...1000 {
                let target = folder.appendingPathComponent(n == 1 ? name : "\(base) (\(n)).\(ext)")
                if renamex_np(file.path, target.path, UInt32(RENAME_EXCL)) != 0 {
                    let reason = errno
                    if reason == EEXIST { continue }
                    if reason == ENOTSUP || reason == ENOSYS || reason == EINVAL {
                        do { try FileManager.default.linkItem(at: file, to: target) }
                        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError { continue }
                    } else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(reason)) }
                }
                finishedURL = target
                status.stringValue = "已保存 " + target.lastPathComponent
                showFile.isHidden = false
                return target
            }
            status.stringValue = "同名文件过多，无法保存。"
        } catch { status.stringValue = "无法保存视频。请检查磁盘空间和文件夹权限。" }
        return nil
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard activeDownload === download, validator == nil, hlsWorker == nil else { return }
        let task = webTask
        clearTask()
        try? task?.finish()
        status.stringValue = "网页下载已中断。请在原网页重新下载。"
    }

    private func clearTask() {
        progressObserver = nil
        activeDownload = nil
        webTask = nil
        outputName = nil
        expectedBytes = nil
        validator = nil
        hlsWorker = nil
        dismissConfirmation = nil
        playerSave = nil
        vimeoSave = nil
        youkuSave = nil
        refreshPlayerButton()
    }

    var isDownloading: Bool { activeDownload != nil || playerSave != nil || vimeoSave != nil || youkuSave != nil || !pendingStarts.isEmpty || !stopping.isEmpty }

    private func finishedStopping(_ download: WKDownload) {
        stopping.remove(ObjectIdentifier(download))
        notifyIfIdle()
    }

    private func notifyIfIdle() {
        guard !isDownloading else { return }
        let callbacks = quitWaiters
        quitWaiters.removeAll()
        for callback in callbacks { callback() }
    }

    func cancelForQuit(completion: (() -> Void)? = nil) {
        if let completion { quitWaiters.append(completion) }
        guard let download = activeDownload else {
            playerSave = nil
            vimeoSave = nil
            youkuSave = nil
            refreshPlayerButton()
            notifyIfIdle()
            return
        }
        let task = webTask
        let check = validator
        let hls = hlsWorker
        let dismiss = dismissConfirmation
        stopping.insert(ObjectIdentifier(download))
        clearTask()
        if let hls {
            // The worker returns only after all segment writes and merging have stopped.
            hls.cancel()
        } else if let check {
            // Its completion retains this specific lease and signals after the reader has stopped.
            check.cancel()
        } else {
            download.cancel { [weak self] _ in
                try? task?.finish()
                self?.finishedStopping(download)
            }
            dismiss?()
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard isDownloading else { return true }
        let warning = NSAlert()
        warning.messageText = "取消当前网页下载并关闭窗口？"
        warning.addButton(withTitle: "继续下载")
        warning.addButton(withTitle: "取消下载并关闭")
        return warning.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        cancelForQuit()
        locationObserver = nil
        originalPage = nil
        expectedVideoID = nil
        openingNavigation = nil
        responsePolicy = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        window = nil
        websiteScope = nil
        connectedStore = nil
    }
}
