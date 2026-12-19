import AppKit

private final class DownloadWindow: NSWindow {
    var onPaste: (() -> Void)?
    var onDelete: (() -> Void)?
    var onStep: ((Int) -> Void)?
    var onPrimary: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if firstResponder is NSTextView { super.keyDown(with: event); return }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "v" { onPaste?(); return }
        switch event.keyCode {
        case 51, 117: onDelete?()
        case 125: onStep?(1)
        case 126: onStep?(-1)
        case 36, 49: onPrimary?()
        default: super.keyDown(with: event)
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSSearchFieldDelegate {
    private let queue = DownloadQueue(maxConcurrentDownloads: DownloadConcurrency.saved())
    private let history = DownloadHistory()
    private let previews = DownloadPreviews()
    private let addLinks = AddLinksWindow()
    private let playlistLoader = PlaylistLoader()
    private let playlistPicker = PlaylistPickerWindow()
    private var playlistRequest: UUID?
    private var playlistAlert: NSAlert?
    private var sessionsRestored = false
    private var pendingPlaylistStart: (() -> Void)?
    private let preferences = PreferencesWindow()
    private let websiteSessions = WebsiteSessions.shared
    private var signIns: [DownloadPlatform: PlatformSignInWindow] = [:]
    private lazy var website = SiteDownloadBrowser(sessions: websiteSessions)
    private var connectedPlatforms: Set<DownloadPlatform> {
        queue.connectedPlatforms.union(websiteSessions.connectedPlatforms)
    }
    private let localPlayer = LocalVideoPlayer()
    private var websiteJobID: UUID?
    private var websiteAttemptID: UUID?
    private var window: DownloadWindow!
    private let drop = DownloadDropView(frame: .zero)
    private let scroll = NSScrollView()
    private let list = NSStackView()
    private let summary = NSTextField(labelWithString: "没有下载")
    private let toolbar = DownloadToolbarView(frame: .zero)
    private var search: NSSearchField { toolbar.searchField }
    private let folderButton = NSButton()
    private var noticeText: String?
    private var renderPending = false
    private var cachedFileSizes: [URL: Int64] = [:]
    private let noMatches = NSTextField(labelWithString: "没有匹配的下载")
    private let clearButton = NSButton()
    private var rows: [UUID: JobRowView] = [:]
    private var rowWidths: [UUID: NSLayoutConstraint] = [:]
    private var visibleIDs: [UUID] = []
    private var selected: UUID?
    private var recorded: Set<UUID> = []
    private var quality: DownloadQuality = .original
    private var folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
    private var checking = false
    private var quitting = false
    private var historyWindow: NSWindow?
    private let historyRows = NSStackView()

    func applicationDidFinishLaunching(_ notification: Notification) {
        YouTubeSession.removeExpiredFiles()
        queue.setSessionRestorePending(true)
        if let path = UserDefaults.standard.string(forKey: "DownloadDestination") {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue {
                folder = URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        quality = UserDefaults.standard.string(forKey: "DownloadQuality").flatMap(DownloadQuality.init(rawValue:)) ?? .original
        NSApp.setActivationPolicy(.regular)
        buildMenu()
        buildWindow()
        queue.onChange = { [weak self] in
            self?.recordCompletedJobs()
            self?.scheduleRender()
        }
        websiteSessions.onChange = { [weak self] platform, cookies in
            guard let self else { return }
            self.queue.setSession(cookies, for: platform)
            self.refreshPreferences()
            self.render()
        }
        websiteSessions.onError = { [weak self] _ in self?.render() }
        queue.onPersistenceError = { [weak self] _ in self?.scheduleRender() }
        let restoredCount = queue.restoreTasks(from: DownloadQueueArchive.applicationArchive())
        if restoredCount > 0 {
            noticeText = "已找回 \(restoredCount) 个未完成任务。点「继续全部」开始；需要登录或重试的任务请单独处理。"
        }
        website.onSaved = { [weak self] file in
            guard let self else { return }
            self.history.record(file)
            if self.historyWindow?.isVisible == true { self.renderHistory() }
        }
        website.onSavedFromPage = { [weak self] source, file in
            guard let self, let id = self.websiteJobID, let attempt = self.websiteAttemptID, self.job(id)?.url == source else { return }
            self.queue.completeFromBrowser(id, attemptID: attempt, file: file)
        }
        render()
        cleanup(folder)
        showWindow(nil)
        websiteSessions.restore { [weak self] in
            guard let self else { return }
            self.sessionsRestored = true
            self.queue.setSessionRestorePending(false)
            self.refreshPreferences()
            let start = self.pendingPlaylistStart
            self.pendingPlaylistStart = nil
            start?()
        }
    }

    private func buildWindow() {
        window = DownloadWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 570),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "VidKeep"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 460)
        window.backgroundColor = .windowBackgroundColor
        let restored = window.setFrameUsingName("DownloadQueueWindowV1")
        window.setFrameAutosaveName("DownloadQueueWindowV1")
        if !restored { window.center() }
        if window.frame.width < 760 || window.frame.height < 460 {
            window.setContentSize(NSSize(width: max(900, window.frame.width), height: max(520, window.frame.height)))
        }
        window.contentView = drop
        drop.onURLs = { [weak self] in self?.enqueue($0) }
        drop.onPaste = { [weak self] in self?.pasteLinks(nil) }
        window.onPaste = { [weak self] in self?.pasteLinks(nil) }
        window.onDelete = { [weak self] in self?.removeSelected() }
        window.onStep = { [weak self] in self?.stepSelection($0) }
        window.onPrimary = { [weak self] in if let id = self?.selected { self?.performPrimary(id) } }

        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.onAdd = { [weak self] in self?.openLinks(nil) }
        toolbar.onPaste = { [weak self] in self?.pasteLinks(nil) }
        toolbar.onToggleAll = { [weak self] in
            guard let self else { return }
            self.noticeText = nil
            if self.canPauseQueue {
                self.queue.pauseAll()
            } else { self.queue.resumeAll() }
        }
        toolbar.onSettings = { [weak self] in self?.showPreferences(nil) }
        toolbar.onFilter = { [weak self] in self?.render() }
        search.delegate = self
        drop.addSubview(toolbar)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 8
        list.edgeInsets = NSEdgeInsets(top: 4, left: 20, bottom: 12, right: 20)
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = list
        drop.addSubview(scroll)

        noMatches.font = .systemFont(ofSize: 13)
        noMatches.textColor = .secondaryLabelColor
        noMatches.translatesAutoresizingMaskIntoConstraints = false
        drop.addSubview(noMatches)

        let footer = NSStackView()
        footer.orientation = .horizontal; footer.alignment = .centerY; footer.spacing = 12
        footer.translatesAutoresizingMaskIntoConstraints = false
        folderButton.isBordered = false
        folderButton.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        folderButton.imagePosition = .imageLeading
        folderButton.font = .systemFont(ofSize: 12)
        folderButton.target = self; folderButton.action = #selector(openDownloadFolder(_:))
        folderButton.setAccessibilityIdentifier("queue.folder")
        folderButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        folderButton.lineBreakMode = .byTruncatingMiddle
        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let historyButton = NSButton(title: "历史记录", target: self, action: #selector(showHistory(_:)))
        historyButton.bezelStyle = .rounded
        historyButton.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        historyButton.imagePosition = .imageLeading
        historyButton.setAccessibilityIdentifier("queue.history")
        clearButton.title = "清理已完成"
        clearButton.bezelStyle = .rounded
        clearButton.target = self; clearButton.action = #selector(clearCompleted(_:))
        clearButton.toolTip = "只清理列表，已下载的文件仍保留"
        clearButton.setAccessibilityLabel("清空已完成的下载")
        for view in [folderButton, summary, NSView(), historyButton, clearButton] { footer.addArrangedSubview(view) }
        drop.addSubview(footer)
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: drop.topAnchor, constant: 40),
            toolbar.leadingAnchor.constraint(equalTo: drop.leadingAnchor, constant: 20),
            toolbar.trailingAnchor.constraint(equalTo: drop.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: drop.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: drop.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), list.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            footer.leadingAnchor.constraint(equalTo: drop.leadingAnchor, constant: 20), footer.trailingAnchor.constraint(equalTo: drop.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: drop.bottomAnchor, constant: -14),
            footer.heightAnchor.constraint(equalToConstant: 28),
            folderButton.widthAnchor.constraint(lessThanOrEqualToConstant: 190),
            noMatches.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), noMatches.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)
        ])
    }

    @objc private func openDownloadFolder(_ sender: Any?) { NSWorkspace.shared.open(folder) }

    private var canPauseQueue: Bool {
        queue.jobs.contains { $0.status == .running || (!queue.isPaused && $0.status == .queued) }
    }
    private var canResumeQueue: Bool {
        queue.jobs.contains { $0.status == .paused || $0.status == .pausing || (queue.isPaused && $0.status == .queued) }
    }

    private func scheduleRender() {
        guard !renderPending else { return }
        renderPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.renderPending = false
            self?.render()
        }
    }

    private func buildMenu() {
        let menu = NSMenu(); NSApp.mainMenu = menu
        func sub(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let content = NSMenu(title: title); item.submenu = content; menu.addItem(item); return content
        }
        func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self; entry.keyEquivalentModifierMask = modifiers
        }
        let app = sub("VidKeep")
        item(app, "关于 VidKeep", #selector(about(_:)))
        item(app, "检查下载组件…", #selector(checkComponents(_:)))
        app.addItem(.separator())
        item(app, "设置…", #selector(showPreferences(_:)), ",")
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 VidKeep", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h").target = NSApp
        let hideOthers = app.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.target = NSApp; hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(.separator())
        app.addItem(withTitle: "退出 VidKeep", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        let file = sub("文件")
        item(file, "搜索…", #selector(toggleSearch(_:)), "f")
        item(file, "打开链接…", #selector(openLinks(_:)), "o")
        item(file, "从剪贴板添加", #selector(pasteLinks(_:)), "v", [.command, .option])
        file.addItem(.separator())
        item(file, "开始下载", #selector(startAll(_:)), "s")
        item(file, "暂停全部下载", #selector(pauseAll(_:)), "s", [.command, .option])
        item(file, "重试全部下载", #selector(retryAll(_:)), "r", [.command, .option])
        file.addItem(.separator())
        item(file, "清空已完成的下载", #selector(clearCompleted(_:)), "k")
        item(file, "清空未激活的下载", #selector(clearInactive(_:)), "k", [.command, .shift])
        file.addItem(.separator())
        file.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = sub("编辑")
        for (name, selector, key) in [("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"), ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: Selector(selector), keyEquivalent: key)
        }
        let browser = sub("浏览器")
        item(browser, "网站登录…", #selector(login(_:)), "l")
        let accountItem = browser.addItem(withTitle: "登录网站", action: nil, keyEquivalent: "")
        let accounts = NSMenu(title: "登录网站")
        for platform in DownloadPlatform.allCases {
            let entry = accounts.addItem(withTitle: platform.title + "…", action: #selector(loginPlatform(_:)), keyEquivalent: "")
            entry.target = self; entry.representedObject = platform.rawValue
        }
        accountItem.submenu = accounts
        item(browser, "清除所有网站会话", #selector(logout(_:)))
        item(browser, "在网页下载窗口打开链接…", #selector(openWebsite(_:)))
        let settings = sub("设置")
        let format = settings.addItem(withTitle: "无损保存为 MP4", action: nil, keyEquivalent: ""); format.state = .on
        settings.addItem(.separator())
        for choice in DownloadQuality.allCases {
            let entry = settings.addItem(withTitle: choice.title, action: #selector(selectQuality(_:)), keyEquivalent: "")
            entry.representedObject = choice.rawValue; entry.target = self
        }
        settings.addItem(.separator())
        item(settings, "保存位置…", #selector(showPreferences(_:)))
        let windows = sub("窗口")
        item(windows, "VidKeep", #selector(showWindow(_:)), "0")
        item(windows, "历史记录", #selector(showHistory(_:)), "h", [.command, .shift])
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = windows
        let help = sub("帮助")
        item(help, "VidKeep 帮助", #selector(showHelp(_:)), "?")
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(selectQuality(_:)):
            item.state = item.representedObject as? String == quality.rawValue ? .on : .off; return true
        case #selector(checkComponents(_:)): return !checking
        case #selector(logout(_:)): return !connectedPlatforms.isEmpty && !queue.hasActiveDownloads && !website.isDownloading
        case #selector(clearCompleted(_:)): return queue.jobs.contains { $0.status == .completed }
        case #selector(pauseAll(_:)): return queue.hasActiveDownloads || queue.jobs.contains { $0.status == .queued }
        case #selector(startAll(_:)): return queue.canResume
        case #selector(retryAll(_:)): return queue.jobs.contains { [.failed, .cancelled].contains($0.status) }
        default: return !quitting
        }
    }

    private func enqueue(_ urls: [URL]) {
        if urls.count == 1, let url = urls.first, PlaylistLoader.looksLikePlaylist(url) {
            importPlaylist(url, options: .standard)
        } else if urls.contains(where: PlaylistLoader.looksLikePlaylist) {
            showDownloadOptions(initialText: urls.map(\.absoluteString).joined(separator: "\n"))
        } else { addJobs(urls, destination: folder, quality: quality, options: .standard) }
    }
    private func addJobs(_ urls: [URL], destination: URL, quality: DownloadQuality, options: DownloadMediaOptions) {
        let added = queue.enqueue(urls: urls, destination: destination, quality: quality, options: options)
        if let id = added.first { selected = id }
        else if let first = urls.first, let existing = queue.jobs.first(where: {
            $0.url == first && $0.destination.standardizedFileURL == destination.standardizedFileURL && $0.quality == quality
                && $0.options == options.normalized
                && $0.status != .completed && $0.status != .cancelled
        }) { selected = existing.id }
        search.stringValue = ""; toolbar.selectedFilter = .all
        let ignored = max(0, urls.count - added.count)
        noticeText = added.isEmpty ? "这些链接已在下载列表中，没有重复添加。"
            : "已添加 \(added.count) 个任务。" + (ignored > 0 ? "跳过 \(ignored) 个重复任务。" : "")
        render(); showWindow(nil)
        window.makeFirstResponder(drop)
    }

    private func showDownloadOptions(initialText: String = "") {
        showWindow(nil)
        addLinks.showDownload(attachedTo: window, initialText: initialText) { [weak self] urls, options, playlist in
            guard let self else { return }
            if playlist, urls.count == 1, let first = urls.first { self.importPlaylist(first, options: options) }
            else { self.addJobs(urls, destination: self.folder, quality: self.quality, options: options) }
        }
    }

    private func importPlaylist(_ url: URL, options: DownloadMediaOptions) {
        guard playlistRequest == nil, window.attachedSheet == nil else {
            message("请先完成或取消当前窗口中的操作，再读取播放列表。")
            return
        }
        let request = UUID(), destination = folder, selectedQuality = quality
        playlistRequest = request
        let alert = NSAlert()
        alert.messageText = "正在读取播放列表…"
        alert.informativeText = "读取后可选择要下载的条目，最多显示前 500 条。"
        alert.addButton(withTitle: "取消")
        let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 280, height: 20))
        spinner.style = .bar; spinner.isIndeterminate = true; spinner.startAnimation(nil)
        alert.accessoryView = spinner
        playlistAlert = alert
        alert.beginSheetModal(for: window) { [weak self] _ in
            guard let self, self.playlistRequest == request, self.playlistAlert != nil else { return }
            self.cancelPlaylistImport()
        }
        let start: () -> Void = { [weak self] in
            guard let self, self.playlistRequest == request else { return }
            let cookies = DownloadPlatform.forURL(url).map { self.queue.cookies(for: $0) } ?? []
            self.playlistLoader.load(url: url, cookies: cookies) { [weak self] result in
                guard let self, self.playlistRequest == request else { return }
                let sheet = self.playlistAlert?.window
                self.playlistAlert = nil
                if let sheet { self.window.endSheet(sheet) }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.playlistRequest == request, !self.quitting else { return }
                    self.playlistRequest = nil
                    switch result {
                    case .success(let playlist):
                        self.playlistPicker.show(attachedTo: self.window, playlist: playlist) { [weak self] urls in
                            self?.addJobs(urls, destination: destination, quality: selectedQuality, options: options)
                        }
                    case .failure(let error): self.message(error.localizedDescription, title: "播放列表")
                    }
                }
            }
        }
        if sessionsRestored { start() } else { pendingPlaylistStart = start }
    }

    private func cancelPlaylistImport() {
        playlistRequest = nil
        pendingPlaylistStart = nil
        playlistLoader.cancel()
        if let sheet = playlistAlert?.window, sheet.sheetParent != nil { window.endSheet(sheet) }
        playlistAlert = nil
        playlistPicker.dismiss()
    }
    private func recordCompletedJobs() {
        var historyChanged = false
        for job in queue.jobs where job.status == .completed && !recorded.contains(job.id) {
            if let file = job.output { history.record(file); historyChanged = true }
            if let notice = job.subtitleNotice {
                let kind = job.options.kind == .audio ? "音频" : "视频"
                let title = job.title.count > 44 ? String(job.title.prefix(43)) + "…" : job.title
                noticeText = "\(kind)已保存，\(notice)。《\(title)》"
            }
            recorded.insert(job.id)
        }
        if historyChanged, historyWindow?.isVisible == true { renderHistory() }
    }

    private func render() {
        recordCompletedJobs()
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = queue.jobs.filter {
            toolbar.selectedFilter.includes($0.status) && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                || $0.url.absoluteString.localizedCaseInsensitiveContains(query))
        }
        let ids = visible.map(\.id)
        if ids != visibleIDs {
            list.arrangedSubviews.forEach { list.removeArrangedSubview($0); $0.removeFromSuperview() }
            for job in visible {
                let row = rows[job.id] ?? makeRow(job.id)
                rows[job.id] = row; list.addArrangedSubview(row)
                rowWidths[job.id]?.isActive = true
            }
            visibleIDs = ids
            let existing = Set(queue.jobs.map(\.id))
            rows = rows.filter { existing.contains($0.key) }
            rowWidths = rowWidths.filter { existing.contains($0.key) }
        }
        if let id = selected, !visibleIDs.contains(id) { selected = nil }
        for job in visible {
            rows[job.id]?.selected = selected == job.id
            rows[job.id]?.apply(presentation(job))
            previews.load(job.thumbnailURL) { [weak self] in self?.render() }
        }
        drop.showsEmpty = queue.jobs.isEmpty && query.isEmpty && toolbar.selectedFilter == .all
        scroll.isHidden = visible.isEmpty
        noMatches.stringValue = query.isEmpty ? "这个分类下还没有任务" : "没有匹配的下载，试试其他关键词"
        noMatches.isHidden = !visible.isEmpty || drop.showsEmpty
        let complete = queue.jobs.filter { $0.status == .completed }.count
        let activeCount = queue.activeJobs.count
        let waitingCount = queue.jobs.filter { $0.status == .queued }.count
        summary.stringValue = queue.jobs.isEmpty ? "没有下载" : "进行中 \(activeCount) · 等待 \(waitingCount) · 完成 \(complete)/\(queue.jobs.count)" + (queue.isPaused ? " · 已暂停" : "")
        summary.toolTip = "\(summary.stringValue)\n最多同时下载 \(queue.maxConcurrentDownloads) 个\n\(folder.path) · \(quality.title)"
        clearButton.isEnabled = complete > 0
        folderButton.title = "保存到：" + folder.lastPathComponent
        folderButton.toolTip = folder.path + " · " + quality.title
        toolbar.update(jobs: queue.jobs, canPause: canPauseQueue,
            canResume: canResumeQueue, noticeText: queue.persistenceIssue ?? websiteSessions.persistenceIssues.sorted { $0.key.rawValue < $1.key.rawValue }.first?.value ?? noticeText,
            isError: queue.persistenceIssue != nil || !websiteSessions.persistenceIssues.isEmpty)
        NSApp.dockTile.badgeLabel = activeCount > 0 ? String(activeCount) : nil
    }
    private func makeRow(_ id: UUID) -> JobRowView {
        let row = JobRowView(frame: .zero)
        rowWidths[id] = row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -40)
        row.onSelect = { [weak self] in
            guard let self else { return }; self.selected = id; self.render(); self.window.makeFirstResponder(self.drop)
        }
        row.onPrimary = { [weak self] in self?.performPrimary(id) }
        row.onCancel = { [weak self] in self?.queue.remove(id) }
        row.onReveal = { [weak self] in if let file = self?.job(id)?.output { self?.reveal(file) } }
        row.onContext = { [weak self] in self?.contextMenu(id) }
        return row
    }
    private func job(_ id: UUID) -> DownloadQueue.Job? { queue.jobs.first { $0.id == id } }
    private func presentation(_ job: DownloadQueue.Job) -> DownloadRowPresentation {
        let state: DownloadRowPresentation.State
        switch job.status {
        case .queued: state = .queued
        case .running: state = .running
        case .pausing, .cancelling, .finalizing: state = .working
        case .paused: state = .paused
        case .completed: state = .finished
        case .needsLogin: state = job.options == .standard && usesWebsiteFallback(job.url) ? .web : .login
        case .failed, .cancelled: state = .failed
        }
        var detail = job.message
        if state == .web {
            switch DownloadPlatform.forURL(job.url) {
            case .vimeo: detail = "可在网页下载作者公开提供的版本"
            case .youku: detail = "请在网页播放原视频，检查是否提供可保存的文件"
            default: detail = "在网页播放视频后，可保存网页当前画质"
            }
        }
        if let file = job.output {
            if cachedFileSizes[file] == nil, let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber {
                cachedFileSizes[file] = size.int64Value
            }
            if let size = cachedFileSizes[file] { detail += " · " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
        }
        let qualityText = job.fromWeb ? "网页画质" : (job.options.kind == .video ? job.quality.title : "")
        let source = [job.url.host ?? "", qualityText, job.options.summary].filter { !$0.isEmpty }.joined(separator: " · ")
        return DownloadRowPresentation(title: job.title, detail: detail, progress: job.progress, state: state,
            thumbnail: previews.image(for: job.thumbnailURL), source: source)
    }
    private func usesWebsiteFallback(_ url: URL) -> Bool {
        let platform = DownloadPlatform.forURL(url)
        return platform == .douyin || platform == .vimeo || platform == .youku
    }
    private func performPrimary(_ id: UUID) {
        guard let task = job(id) else { return }
        switch task.status {
        case .running, .queued: queue.pause(id)
        case .paused: queue.resume(id)
        case .failed, .cancelled: queue.retry(id)
        case .needsLogin:
            if task.options == .standard && usesWebsiteFallback(task.url) { openWebsiteFor(task) }
            else if DownloadPlatform.forURL(task.url) != nil { signInFor(task.url, retry: task.id) }
            else { openWebsiteFor(task) }
        case .completed: if let file = task.output { open(file) }
        case .pausing, .cancelling, .finalizing: break
        }
    }
    private func contextMenu(_ id: UUID) -> NSMenu {
        let menu = NSMenu()
        guard let task = job(id) else { return menu }
        func add(_ title: String, _ command: String) {
            let item = menu.addItem(withTitle: title, action: #selector(rowCommand(_:)), keyEquivalent: "")
            item.target = self; item.identifier = NSUserInterfaceItemIdentifier(command); item.representedObject = id.uuidString
        }
        switch task.status {
        case .running, .queued: add("暂停", "primary")
        case .paused: add("继续下载", "primary")
        case .failed, .cancelled: add("重试", "primary")
        case .needsLogin: add(task.options == .standard && usesWebsiteFallback(task.url) ? "在网页中下载…" : "登录后继续", "primary")
        case .completed: add("打开文件", "primary"); add("在访达中显示", "reveal"); add("再次下载", "again")
        case .pausing, .cancelling, .finalizing: break
        }
        if DownloadPlatform.forURL(task.url) != nil && ([.failed, .paused, .cancelled].contains(task.status) || (task.status == .needsLogin && usesWebsiteFallback(task.url))) {
            add("登录或验证后重试…", "login")
        }
        if task.options == .standard, [.failed, .needsLogin, .paused].contains(task.status),
           !(task.status == .needsLogin && usesWebsiteFallback(task.url)) { add("在网页中下载…", "website") }
        menu.addItem(.separator())
        add("拷贝链接", "copy")
        add(task.status == .completed ? "从列表移除" : "取消并移除", "remove")
        return menu
    }
    @objc private func rowCommand(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let id = UUID(uuidString: value), let task = job(id) else { return }
        switch item.identifier?.rawValue {
        case "primary": performPrimary(id)
        case "reveal": if let file = task.output { reveal(file) }
        case "again": addJobs([task.url], destination: task.destination, quality: task.quality, options: task.options)
        case "login": signInFor(task.url, retry: task.id)
        case "website": openWebsiteFor(task)
        case "copy": NSPasteboard.general.clearContents(); NSPasteboard.general.setString(task.url.absoluteString, forType: .string)
        case "remove": queue.remove(id)
        default: break
        }
    }
    private func removeSelected() { if let selected { queue.remove(selected) } }
    private func stepSelection(_ step: Int) {
        guard !visibleIDs.isEmpty else { return }
        let index = selected.flatMap { visibleIDs.firstIndex(of: $0) } ?? (step > 0 ? -1 : visibleIDs.count)
        selected = visibleIDs[min(visibleIDs.count - 1, max(0, index + step))]
        render()
        if let selected, let row = rows[selected] { list.scrollToVisible(row.frame) }
    }

    @objc func paste(_ sender: Any?) { pasteLinks(sender) }
    @objc private func pasteLinks(_ sender: Any?) {
        let text = NSPasteboard.general.string(forType: .string) ?? NSPasteboard.general.string(forType: .URL) ?? ""
        do { enqueue(try LinkInput.parse(text)) }
        catch { showDownloadOptions(initialText: text) }
    }
    @objc private func openLinks(_ sender: Any?) {
        showDownloadOptions()
    }
    @objc private func toggleSearch(_ sender: Any?) {
        showWindow(nil)
        window.makeFirstResponder(search)
        search.selectText(nil)
    }
    func controlTextDidChange(_ obj: Notification) { render() }
    @objc private func startAll(_ sender: Any?) { queue.resumeAll() }
    @objc private func pauseAll(_ sender: Any?) { queue.pauseAll() }
    @objc private func retryAll(_ sender: Any?) { for task in queue.jobs where [.failed, .cancelled].contains(task.status) { queue.retry(task.id) } }
    @objc private func clearCompleted(_ sender: Any?) { queue.clearCompleted() }
    @objc private func clearInactive(_ sender: Any?) {
        for task in queue.jobs where ![.running, .pausing, .cancelling].contains(task.status) { queue.remove(task.id) }
    }
    @objc private func selectQuality(_ item: NSMenuItem) {
        if let raw = item.representedObject as? String, let choice = DownloadQuality(rawValue: raw) { setQuality(choice) }
    }
    private func setQuality(_ choice: DownloadQuality) {
        quality = choice; UserDefaults.standard.set(choice.rawValue, forKey: "DownloadQuality"); refreshPreferences(); render()
    }
    private func setConcurrency(_ limit: Int) {
        queue.maxConcurrentDownloads = DownloadConcurrency.save(limit)
        refreshPreferences()
        render()
    }
    @objc private func showPreferences(_ sender: Any?) {
        preferences.show(folder: folder, quality: quality, connectedPlatforms: connectedPlatforms,
            maxConcurrentDownloads: queue.maxConcurrentDownloads,
            onFolder: { [weak self] folder in
                guard let self else { return }; self.folder = folder
                UserDefaults.standard.set(folder.path, forKey: "DownloadDestination")
                self.cleanup(folder); self.render()
            }, onQuality: { [weak self] in self?.setQuality($0) }, onConcurrency: { [weak self] in self?.setConcurrency($0) },
            onLogin: { [weak self] in self?.signInFor($0.homeURL) },
            onLogout: { [weak self] in self?.logoutPlatform($0) }, onComponents: { [weak self] in self?.checkComponents(nil) })
    }
    private func refreshPreferences() {
        preferences.refresh(folder: folder, quality: quality, connectedPlatforms: connectedPlatforms,
                            maxConcurrentDownloads: queue.maxConcurrentDownloads)
    }
    private func cleanup(_ folder: URL) { DispatchQueue.global(qos: .utility).async { DownloadTaskStore.cleanup(destination: folder) } }
    @objc private func login(_ sender: Any?) {
        if let selected, let task = job(selected), DownloadPlatform.forURL(task.url) != nil {
            signInFor(task.url, retry: task.id)
        } else { showPreferences(nil); preferences.selectAccounts() }
    }
    @objc private func loginPlatform(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let platform = DownloadPlatform(rawValue: raw) else { return }
        signInFor(platform.homeURL)
    }
    private func signInFor(_ url: URL, retry: UUID? = nil) {
        guard let platform = DownloadPlatform.forURL(url) else { return }
        guard !websiteSessions.clearingPlatforms.contains(platform) else {
            message("正在清除这个网站的已保存会话，请稍候再登录。"); return
        }
        let initialStatus = retry.flatMap { job($0)?.status }
        let signIn = signIns[platform] ?? PlatformSignInWindow(sessions: websiteSessions)
        signIns[platform] = signIn
        signIn.open(platform: platform, video: url) { [weak self] cookies in
            guard let self else { return }; self.queue.setSession(cookies, for: platform)
            self.refreshPreferences()
            self.queue.resumeAfterLogin(for: platform)
            if let retry, let initialStatus, [.failed, .cancelled].contains(initialStatus),
               self.job(retry)?.status == initialStatus, !self.queue.isPaused { self.queue.retry(retry) }
            self.showWindow(nil)
        }
    }
    @objc private func logout(_ sender: Any?) {
        guard !queue.hasActiveDownloads && !website.isDownloading else { message("请先暂停队列下载，并等待网页下载结束，再清除网站会话。"); return }
        cancelPlaylistImport()
        DownloadPlatform.allCases.forEach { website.clearSession(for: $0) }
        signIns.values.forEach { $0.dismiss() }; signIns.removeAll()
        queue.clearSessions()
        DownloadPlatform.allCases.forEach { platform in
            websiteSessions.clear(platform) { [weak self] in self?.refreshPreferences() }
        }
        refreshPreferences()
    }
    private func logoutPlatform(_ platform: DownloadPlatform) {
        guard !queue.activeJobs.contains(where: { DownloadPlatform.forURL($0.url) == platform }) && !website.isDownloading else {
            message("请先暂停这个网站的队列下载，并等待网页下载结束，再清除会话。"); return
        }
        cancelPlaylistImport()
        website.clearSession(for: platform)
        signIns.removeValue(forKey: platform)?.dismiss()
        queue.clearSession(for: platform)
        websiteSessions.clear(platform) { [weak self] in self?.refreshPreferences() }
        refreshPreferences()
    }
    @objc private func openWebsite(_ sender: Any?) {
        if let selected, let job = job(selected) { openWebsiteFor(job); return }
        addLinks.show(attachedTo: window, singleLink: true) { [weak self] urls in
            guard let self, let first = urls.first, !self.website.isDownloading else { return }
            self.websiteJobID = nil; self.websiteAttemptID = nil
            self.website.open(url: first, destination: self.folder,
                              dataStore: DownloadPlatform.forURL(first).flatMap { self.websiteSessions.approvedStore(for: $0) })
        }
    }
    private func openWebsiteFor(_ task: DownloadQueue.Job) {
        guard task.options == .standard else {
            message("网页下载窗口只保存完整视频。这个任务选择了音频、字幕或片段，请使用队列下载；需要登录时可先连接网站再重试。")
            return
        }
        guard !website.isDownloading else { message("网页窗口中已有下载，请等它完成后再打开另一个链接。"); return }
        websiteJobID = task.id
        websiteAttemptID = task.attemptID
        website.open(url: task.url, destination: task.destination,
                     dataStore: DownloadPlatform.forURL(task.url).flatMap { websiteSessions.approvedStore(for: $0) })
    }
    @objc private func checkComponents(_ sender: Any?) {
        guard !checking else { return }; checking = true
        ComponentCheck.run { [weak self] report in self?.checking = false; self?.message(report, title: "下载组件检查") }
    }

    @objc private func showHistory(_ sender: Any?) {
        if historyWindow == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            panel.title = "历史记录 · VidKeep"; panel.isReleasedWhenClosed = false
            panel.minSize = NSSize(width: 480, height: 300); panel.center()
            let container = panel.contentView!
            let historyScroll = NSScrollView(); historyScroll.hasVerticalScroller = true; historyScroll.drawsBackground = false
            historyScroll.translatesAutoresizingMaskIntoConstraints = false; container.addSubview(historyScroll)
            historyRows.orientation = .vertical; historyRows.spacing = 6; historyRows.alignment = .leading
            historyRows.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
            historyRows.translatesAutoresizingMaskIntoConstraints = false; historyScroll.documentView = historyRows
            let clear = NSButton(title: "清空历史记录", target: self, action: #selector(clearHistory(_:)))
            clear.bezelStyle = .rounded; clear.translatesAutoresizingMaskIntoConstraints = false; container.addSubview(clear)
            NSLayoutConstraint.activate([
                historyScroll.topAnchor.constraint(equalTo: container.topAnchor), historyScroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                historyScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor), historyScroll.bottomAnchor.constraint(equalTo: clear.topAnchor, constant: -8),
                clear.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14), clear.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
                historyRows.widthAnchor.constraint(equalTo: historyScroll.contentView.widthAnchor), historyRows.topAnchor.constraint(equalTo: historyScroll.contentView.topAnchor),
                historyRows.leadingAnchor.constraint(equalTo: historyScroll.contentView.leadingAnchor)
            ])
            historyWindow = panel
        }
        renderHistory(); historyWindow?.makeKeyAndOrderFront(nil)
    }
    private func renderHistory() {
        historyRows.arrangedSubviews.forEach { historyRows.removeArrangedSubview($0); $0.removeFromSuperview() }
        if history.entries.isEmpty {
            let label = NSTextField(labelWithString: "还没有已完成的下载。")
            label.textColor = .secondaryLabelColor; historyRows.addArrangedSubview(label)
        }
        for entry in history.entries {
            let row = JobRowView(frame: .zero)
            row.apply(DownloadRowPresentation(title: entry.title, detail: "下载完成", state: .finished, source: entry.file.deletingLastPathComponent().path))
            row.onPrimary = { [weak self] in self?.open(entry.file) }
            row.onReveal = { [weak self] in self?.reveal(entry.file) }
            row.onCancel = { [weak self] in self?.history.remove(entry.id); self?.renderHistory() }
            row.onContext = { [weak self] in self?.historyMenu(entry.id) }
            historyRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: historyRows.widthAnchor, constant: -20).isActive = true
        }
    }
    @objc private func clearHistory(_ sender: Any?) { history.clear(); renderHistory() }
    private func historyMenu(_ id: UUID) -> NSMenu {
        let menu = NSMenu()
        for (title, command) in [("打开文件", "open"), ("在访达中显示", "reveal"), ("从历史记录移除", "remove")] {
            let item = menu.addItem(withTitle: title, action: #selector(historyCommand(_:)), keyEquivalent: "")
            item.target = self; item.identifier = NSUserInterfaceItemIdentifier(command); item.representedObject = id.uuidString
        }
        return menu
    }
    @objc private func historyCommand(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let id = UUID(uuidString: value),
              let entry = history.entries.first(where: { $0.id == id }) else { return }
        switch item.identifier?.rawValue {
        case "open": open(entry.file)
        case "reveal": reveal(entry.file)
        case "remove": history.remove(id); renderHistory()
        default: break
        }
    }
    private func fileExists(_ file: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.type]) as? FileAttributeType == .typeRegular
    }
    private func open(_ file: URL) {
        guard fileExists(file) else { message("找不到这个文件。它可能已经移动或删除。你可以从下载列表再次下载。"); return }
        if ["srt", "vtt", "ass", "m4a", "mp3", "opus", "ogg", "flac", "wav", "aac", "ac3", "eac3", "mka"].contains(file.pathExtension.lowercased()) {
            if !NSWorkspace.shared.open(file) { reveal(file) }
            return
        }
        if !localPlayer.open(file) { message("未能打开这个本地视频。请试试在访达中显示。") }
    }
    private func reveal(_ file: URL) {
        guard fileExists(file) else { message("找不到这个文件。它可能已经移动或删除。"); return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
    private func message(_ text: String, title: String = "VidKeep") {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = text; alert.addButton(withTitle: "好")
        if let parent = NSApp.keyWindow, parent.attachedSheet == nil { alert.beginSheetModal(for: parent) }
        else { alert.runModal() }
    }
    @objc private func about(_ sender: Any?) { NSApp.orderFrontStandardAboutPanel(nil) }
    @objc private func showHelp(_ sender: Any?) {
        message("拖入视频链接，或按 ⌘V 直接添加。多条链接可以一起粘贴，也可以点「添加链接」输入。打开链接时可选择播放列表、字幕、仅音频和片段。播放列表先选条目；字幕另存SRT；片段默认按关键帧无损截取，精准截取会重新编码，可能需要先下载整条视频。\n\n默认最多同时下载 3 个任务，其余自动排队。每行可以暂停、继续、重试或移除；已完成的文件可以打开或在访达中显示。清空列表和历史不会删除视频文件。\n\n按 ⌘, 设置保存位置、画质和同时下载数量（1–5 个）。保存位置和画质只影响之后添加的任务；调低同时下载数量不会中断已开始的任务。在「浏览器 → 网站登录」连接对应网站；登录会话会在本机保存并自动恢复，网站要求验证时仍需重新登录。未完成任务会自动保存在本机，重启后点「继续全部」或单个任务的继续按钮，即可尝试接着下载。需要登录和失败的任务会保留原因，需单独处理。", title: "VidKeep 使用帮助")
    }
    @objc private func showWindow(_ sender: Any?) {
        if window.isMiniaturized { window.deminiaturize(nil) }; window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(nil); return true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateLater }
        guard queue.hasActiveDownloads || queue.jobs.contains(where: { $0.status == .finalizing || $0.status == .cancelling })
            || website.isDownloading || (queue.hasUnfinished && queue.persistenceIssue != nil) else { cancelPlaylistImport(); return .terminateNow }
        let alert = NSAlert(); alert.messageText = "退出前暂停所有下载？"
        alert.informativeText = queue.persistenceIssue != nil
            ? "任务记录暂时无法保存。退出会保留已下载的部分，但本次任务列表可能无法恢复。网页窗口中的下载会取消。"
            : "等待所有任务暂停后退出，已下载的部分和任务会保留。下次打开后点继续即可；网页窗口中的下载会取消。"
        alert.addButton(withTitle: "留在 VidKeep"); alert.addButton(withTitle: "暂停并退出")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        quitting = true
        cancelPlaylistImport()
        var waiting = 2
        let finished: () -> Void = {
            waiting -= 1
            guard waiting == 0 else { return }
            DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        website.cancelForQuit(completion: finished)
        queue.pauseAll(completion: finished)
        return .terminateLater
    }
}
