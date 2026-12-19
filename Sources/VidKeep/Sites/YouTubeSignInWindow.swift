import AppKit
import WebKit

final class PlatformSignInWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private let sessions: WebsiteSessions
    init(sessions: WebsiteSessions = .shared) {
        self.sessions = sessions
        super.init()
    }
    private var window: NSWindow?
    private var browser: WKWebView?
    private var observer: NSKeyValueObservation?
    private var stateObservers: [NSKeyValueObservation] = []
    private let back = NSButton(title: "后退", target: nil, action: nil)
    private let loading = NSProgressIndicator()
    private let location = NSTextField(labelWithString: "")
    private let note = NSTextField(wrappingLabelWithString: "")
    private let done = NSButton(title: "使用当前网页会话", target: nil, action: nil)
    private let visitVideo = NSButton(title: "前往视频", target: nil, action: nil)
    private let reopenLogin = NSButton(title: "重新打开登录", target: nil, action: nil)
    // Main page and identity popup can finish independently. Keep their failures separate.
    private var navigationFailures: [ObjectIdentifier: String] = [:]
    private var platform: DownloadPlatform?
    private var targetVideo: URL?
    private var connected = false
    /// Shared with this platform’s in-app download browser only after the user accepts the session.
    var websiteDataStore: WKWebsiteDataStore? {
        connected ? browser?.configuration.websiteDataStore : nil
    }
    private var requestID = UUID()
    private var readingSession: UUID?
    private var popup: NSWindow?
    private var popupBrowser: WKWebView?
    private var popupObserver: NSKeyValueObservation?
    private var popupStateObservers: [NSKeyValueObservation] = []
    private let popupBack = NSButton(title: "后退", target: nil, action: nil)
    private let popupLocation = NSTextField(labelWithString: "")
    private let popupLoading = NSProgressIndicator()
    private let popupNote = NSTextField(wrappingLabelWithString: "")
    private let popupRetry = NSButton(title: "重新打开登录", target: nil, action: nil)
    private var instructions: String {
        "请在网页完成登录或验证，再点「使用当前网页会话」。会话会保存在本机，下次打开自动恢复。"
    }
    private var completion: (([HTTPCookie]) -> Void)?

    func open(video: URL, completion: @escaping ([HTTPCookie]) -> Void) {
        guard YouTubeSession.accepts(video) else { return }
        open(platform: .youtube, video: video, completion: completion)
    }

    func open(platform: DownloadPlatform, video: URL?, completion: @escaping ([HTTPCookie]) -> Void) {
        if let video, DownloadPlatform.forURL(video) != platform { return }
        let target = video.flatMap { url -> URL? in
            url.path.isEmpty || url.path == "/" ? (url.query?.isEmpty == false ? url : nil) : url
        }
        if let window, self.platform == platform {
            requestID = UUID()
            self.completion = completion
            done.isEnabled = true
            if let target { targetVideo = target }
            refreshVideoButton()
            if !navigationFailures.isEmpty {
                restartSignIn()
            } else if target != nil, canVisitTarget, browser?.url != target { goToVideo() }
            refreshNavigationStatus()
            (popup ?? window).makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        dismiss()
        self.platform = platform
        connected = sessions.approvedStore(for: platform) != nil
        targetVideo = target
        self.completion = completion
        let config = WKWebViewConfiguration()
        config.websiteDataStore = sessions.store(for: platform)
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 720),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        win.title = "登录 \(platform.title) · VidKeep"
        win.minSize = NSSize(width: 650, height: 480)
        win.isReleasedWhenClosed = false
        win.delegate = self
        let navigationBar = makeNavigationBar(back: back, address: location, spinner: loading)
        note.stringValue = instructions
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 620
        done.bezelStyle = .rounded
        done.target = self
        done.action = #selector(finishSignIn)
        visitVideo.bezelStyle = .rounded
        visitVideo.target = self
        visitVideo.action = #selector(goToVideo)
        visitVideo.setContentHuggingPriority(.required, for: .horizontal)
        reopenLogin.bezelStyle = .rounded
        reopenLogin.target = self
        reopenLogin.action = #selector(restartSignIn)
        reopenLogin.isHidden = true
        reopenLogin.setContentHuggingPriority(.required, for: .horizontal)
        let bar = NSStackView(views: [note, reopenLogin, visitVideo, done])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 12
        done.setContentHuggingPriority(.required, for: .horizontal)
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        guard let view = win.contentView else { return }
        for item in [navigationBar, web, bar] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        NSLayoutConstraint.activate([
            navigationBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            navigationBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            navigationBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            web.topAnchor.constraint(equalTo: navigationBar.bottomAnchor, constant: 8),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -12),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            bar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12)
        ])
        observer = web.observe(\.url, options: [.new]) { [weak self] _, _ in
            self?.refreshNavigationStatus()
        }
        stateObservers = observeNavigation(web)
        window = win
        browser = web
        refreshNavigationStatus()
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let entry = connected ? (video ?? platform.homeURL) : platform.entryURL(video: video)
        web.load(URLRequest(url: entry))
    }

    private func makeNavigationBar(back: NSButton, address: NSTextField, spinner: NSProgressIndicator) -> NSStackView {
        back.bezelStyle = .rounded
        back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        back.imagePosition = .imageLeading
        back.target = self
        back.action = #selector(goBack(_:))
        back.keyEquivalent = "["
        back.keyEquivalentModifierMask = [.command]
        back.toolTip = "返回上一页（⌘[），可重新选择登录或验证方式。"
        back.setAccessibilityLabel("返回上一个登录页面")
        back.setContentHuggingPriority(.required, for: .horizontal)
        address.stringValue = ""
        address.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        address.lineBreakMode = .byTruncatingMiddle
        address.isSelectable = true
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel("网页正在加载")
        let bar = NSStackView(views: [back, address, spinner])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 12
        return bar
    }

    private func observeNavigation(_ web: WKWebView) -> [NSKeyValueObservation] {
        [web.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in self?.refreshNavigationStatus() },
         web.observe(\.isLoading, options: [.new]) { [weak self] _, _ in self?.refreshNavigationStatus() }]
    }

    private func refreshNavigationControls(_ web: WKWebView?, back: NSButton,
                                           address: NSTextField, spinner: NSProgressIndicator) {
        back.isEnabled = web?.canGoBack == true && readingSession != requestID
        if let url = web?.url, let scheme = url.scheme, let host = url.host {
            // Keep signed query parameters and account details out of the address label.
            address.stringValue = scheme + "://" + host + (url.port.map { ":\($0)" } ?? "")
        } else { address.stringValue = "" }
        if web?.isLoading == true { spinner.startAnimation(nil) }
        else { spinner.stopAnimation(nil) }
    }

    @objc private func goBack(_ sender: NSButton) {
        let web = sender === popupBack ? popupBrowser : browser
        guard readingSession != requestID, let web, web.canGoBack else { return }
        // Preserve WebKit's history and session. Policy below rejects a POST replay.
        web.goBack()
    }

    /// A platform's own login pages and separate identity providers must finish before leaving them.
    private func isContentPage(_ url: URL?) -> Bool {
        guard let platform, let url, platform.isPlatformPage(url) else { return false }
        let authParts = Set(["login", "log-in", "log_in", "signin", "sign-in", "sign_in",
                             "passport", "oauth", "oauth2", "sso", "authorize", "auth", "accounts"])
        let hostLabel = url.host?.lowercased().split(separator: ".").first.map(String.init) ?? ""
        let components = url.path.lowercased().split(separator: "/").map(String.init)
        return !authParts.contains(hostLabel) && !components.contains(where: authParts.contains)
    }

    private var popupAllowsLeaving: Bool {
        navigationFailures.isEmpty && (popup == nil || (popupBrowser?.isLoading == false && isContentPage(popupBrowser?.url)))
    }

    private var canVisitTarget: Bool {
        guard let platform, let targetVideo, DownloadPlatform.forURL(targetVideo) == platform,
              let browser, !browser.isLoading, isContentPage(browser.url) else { return false }
        return popupAllowsLeaving
    }

    private func refreshVideoButton() {
        visitVideo.isHidden = targetVideo == nil
        visitVideo.isEnabled = canVisitTarget
    }

    private func refreshNavigationStatus() {
        let issue = popupBrowser.flatMap { navigationFailures[ObjectIdentifier($0)] }
            ?? browser.flatMap { navigationFailures[ObjectIdentifier($0)] }
        let isLoading = browser?.isLoading == true || popupBrowser?.isLoading == true
        note.stringValue = issue ?? (readingSession == requestID ? "正在保存网页会话…" :
            (isLoading ? "网页正在加载，请稍候…" : instructions))
        reopenLogin.isHidden = issue == nil
        done.isEnabled = canAcceptSession
        done.toolTip = done.isEnabled ? "保存此网站的网页会话" : "完成验证并返回网站后即可保存会话。"
        popupNote.stringValue = issue ?? (popupBrowser?.isLoading == true ? "网页正在加载，请稍候…" : "请完成验证；需要换一种方式时可点「后退」。")
        popupRetry.isHidden = issue == nil
        refreshNavigationControls(browser, back: back, address: location, spinner: loading)
        refreshNavigationControls(popupBrowser, back: popupBack, address: popupLocation, spinner: popupLoading)
        refreshVideoButton()
    }

    private var canAcceptSession: Bool {
        completion != nil && readingSession != requestID && navigationFailures.isEmpty
            && browser?.isLoading == false && isContentPage(browser?.url) && popupAllowsLeaving
    }

    private func recordNavigationFailure(_ message: String, in webView: WKWebView) {
        guard webView === browser || webView === popupBrowser else { return }
        navigationFailures[ObjectIdentifier(webView)] = message
        refreshNavigationStatus()
    }

    @objc private func restartSignIn() {
        guard !navigationFailures.isEmpty, let platform, let browser else { return }
        // Never replay a failed identity-provider POST or clear the user's saved login.
        requestID = UUID()
        browser.stopLoading()
        closePopup()
        navigationFailures.removeAll()
        refreshNavigationStatus()
        let entry = platform.entryURL(video: targetVideo)
        browser.load(URLRequest(url: entry))
    }

    @objc private func goToVideo() {
        guard canVisitTarget, let targetVideo, let browser else { return }
        if popup != nil { closePopup() }
        browser.load(URLRequest(url: targetVideo))
    }

    // Keep the same window; the session manager observes and saves later cookie changes.
    private func hideConnectedWindow() {
        completion = nil
        requestID = UUID()
        done.isEnabled = true
        closePopup()
        browser?.pauseAllMediaPlayback(completionHandler: nil)
        window?.orderOut(nil)
    }

    @objc private func finishSignIn() {
        guard completion != nil, done.isEnabled else { return }
        guard canAcceptSession, let web = browser, let platform else {
            note.stringValue = "请完成网页操作并返回该平台，再点「使用当前网页会话」。"
            return
        }
        done.isEnabled = false
        let currentRequest = requestID
        readingSession = currentRequest
        refreshNavigationStatus()
        web.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self, weak web] cookies in
            guard let self, let web, self.browser === web, self.requestID == currentRequest else { return }
            self.readingSession = nil
            self.refreshNavigationStatus()
            guard self.navigationFailures.isEmpty else {
                self.refreshNavigationStatus()
                return
            }
            guard self.platform == platform, self.canAcceptSession else {
                self.note.stringValue = "请完成网页操作并返回该平台，再点「使用当前网页会话」。"
                return
            }
            let session = PlatformSession.filtered(cookies, for: platform)
            guard !session.isEmpty else {
                self.note.stringValue = "网页还没有提供可用于 \(platform.title) 的会话，请在网页完成操作后重试。"
                return
            }
            let callback = self.completion
            guard self.sessions.connect(session, for: platform, store: web.configuration.websiteDataStore) else {
                self.note.stringValue = "此网页会话已被清除，请重新打开登录窗口。"
                return
            }
            self.connected = true
            self.hideConnectedWindow()
            callback?(session)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let platform, let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if [.backForward, .formResubmitted].contains(navigationAction.navigationType), navigationAction.targetFrame?.isMainFrame != false,
           !["GET", "HEAD"].contains(navigationAction.request.httpMethod?.uppercased() ?? "GET") {
            recordNavigationFailure("上一步需要重新提交表单。为避免重复验证，请点「重新打开登录」再选择其他方式；已有登录会保留。", in: webView)
            decisionHandler(.cancel)
            return
        }
        if url.absoluteString == "about:blank" { decisionHandler(.allow); return }
        guard DownloadPlatform.secureHost(url) != nil,
              navigationAction.targetFrame?.isMainFrame == false || platform.allowsNavigation(to: url) else {
            if navigationAction.targetFrame?.isMainFrame != false {
                recordNavigationFailure("这个登录页面使用了尚未支持的跳转，请后退或重新打开登录，再选择其他登录方式。", in: webView)
            }
            decisionHandler(.cancel)
            return
        }
        if navigationAction.navigationType == .backForward, navigationAction.targetFrame?.isMainFrame != false {
            navigationFailures.removeValue(forKey: ObjectIdentifier(webView))
            refreshNavigationStatus()
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard let platform, let url = navigationResponse.response.url else { decisionHandler(.cancel); return }
        if url.absoluteString == "about:blank" { decisionHandler(.allow); return }
        guard DownloadPlatform.secureHost(url) != nil,
              !navigationResponse.isForMainFrame || platform.allowsNavigation(to: url) else {
            if navigationResponse.isForMainFrame {
                recordNavigationFailure("此跳转超出了当前平台的登录范围。请后退或重新打开登录，再选择其他登录方式。", in: webView)
            }
            decisionHandler(.cancel)
            return
        }
        if navigationResponse.isForMainFrame,
           let response = navigationResponse.response as? HTTPURLResponse, response.statusCode >= 400 {
            recordNavigationFailure("登录页面返回错误（\(response.statusCode)）。点「重新打开登录」再试；已有登录会保留。", in: webView)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let platform, let parent = window, parent.isVisible, completion != nil, navigationAction.targetFrame == nil,
              let url = navigationAction.request.url,
              url.absoluteString == "about:blank" || platform.allowsNavigation(to: url) else { return nil }
        if webView === popupBrowser {
            // A site's search tab may open a video in another tab. Use that same site tab and its existing store.
            if isContentPage(webView.url), isContentPage(url),
               navigationAction.sourceFrame.isMainFrame || isContentPage(navigationAction.sourceFrame.request.url) {
                webView.load(navigationAction.request)
            }
            return nil
        }
        guard webView === browser else { return nil }
        closePopup()
        // Keep the provider's real window.opener semantics for sites that authenticate in a popup.
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.navigationDelegate = self
        child.uiDelegate = self
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 660),
                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 500, height: 400)
        win.delegate = self
        win.title = "\(platform.title) · 身份验证"
        let header = makeNavigationBar(back: popupBack, address: popupLocation, spinner: popupLoading)
        popupNote.font = .systemFont(ofSize: 12)
        popupNote.textColor = .secondaryLabelColor
        popupNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        popupRetry.bezelStyle = .rounded
        popupRetry.target = self
        popupRetry.action = #selector(restartSignIn)
        popupRetry.setContentHuggingPriority(.required, for: .horizontal)
        let footer = NSStackView(views: [popupNote, popupRetry])
        footer.spacing = 12
        footer.alignment = .centerY
        if let content = win.contentView {
            for view in [header, child, footer] {
                view.translatesAutoresizingMaskIntoConstraints = false
                content.addSubview(view)
            }
            NSLayoutConstraint.activate([
                header.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
                header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
                header.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
                child.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
                child.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                child.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
                footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
                footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
                footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
            ])
        }
        popupBrowser = child
        popup = win
        refreshNavigationStatus()
        popupStateObservers = observeNavigation(child)
        popupObserver = child.observe(\.url, options: [.new]) { [weak self, weak win] view, _ in
            self?.refreshNavigationStatus()
            if let url = view.url, let host = DownloadPlatform.secureHost(url) {
                win?.title = (self?.isContentPage(url) == true ? "网页" : "身份验证") + " · https://" + host
            }
        }
        parent.addChildWindow(win, ordered: .above)
        win.center()
        win.makeKeyAndOrderFront(nil)
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === popupBrowser { closePopup() }
    }

    private func closePopup() {
        guard let win = popup else { return }
        popupObserver = nil
        popupStateObservers.removeAll()
        if let popupBrowser { navigationFailures.removeValue(forKey: ObjectIdentifier(popupBrowser)) }
        popupBrowser?.navigationDelegate = nil
        popupBrowser?.uiDelegate = nil
        popupBrowser?.stopLoading()
        popupBrowser = nil
        popup = nil
        win.delegate = nil
        window?.removeChildWindow(win)
        win.close()
        refreshNavigationStatus()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let issue = error as NSError
        guard issue.code != NSURLErrorCancelled,
              !(issue.domain == WKError.errorDomain && issue.code == 102) else { return }
        recordNavigationFailure("登录网页无法连接。请检查网络，再点「重新打开登录」；已有登录会保留。", in: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === browser || webView === popupBrowser else { return }
        navigationFailures.removeValue(forKey: ObjectIdentifier(webView))
        refreshNavigationStatus()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === browser || webView === popupBrowser else { return }
        refreshNavigationStatus()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window, connected {
            hideConnectedWindow()
            return false
        }
        return true
    }

    func dismiss() {
        requestID = UUID()
        completion = nil
        connected = false
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow, closing === popup {
            popupObserver = nil
            popupStateObservers.removeAll()
            if let popupBrowser { navigationFailures.removeValue(forKey: ObjectIdentifier(popupBrowser)) }
            popupBrowser?.navigationDelegate = nil
            popupBrowser?.uiDelegate = nil
            popupBrowser = nil
            popup = nil
            window?.removeChildWindow(closing)
            refreshNavigationStatus()
            return
        }
        closePopup()
        let unaccepted = platform.flatMap { sessions.connectedPlatforms.contains($0) ? nil : $0 }
        platform = nil
        targetVideo = nil
        connected = false
        requestID = UUID()
        observer = nil
        stateObservers.removeAll()
        browser?.stopLoading()
        browser?.navigationDelegate = nil
        browser?.uiDelegate = nil
        browser = nil
        window = nil
        completion = nil
        navigationFailures.removeAll()
        reopenLogin.isHidden = true
        done.isEnabled = true
        if let unaccepted, !sessions.clearingPlatforms.contains(unaccepted) {
            sessions.clear(unaccepted, completion: {})
        }
    }
}

typealias YouTubeSignInWindow = PlatformSignInWindow
