import AppKit

private final class SettingsDocument: NSView {
    override var isFlipped: Bool { true }
}

private final class SettingsPathControl: NSPathControl {
    // The form determines the width. A long folder path must not enlarge its window.
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height)
    }
}

final class PreferencesWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let sectionNames = ["下载", "网站登录", "下载组件"]
    private let sectionSymbols = ["arrow.down.circle", "person.crop.circle", "gearshape"]
    private let sectionColors: [NSColor] = [.systemBlue, .systemRed, .systemTeal]
    private let sidebar = NSTableView()
    private let documents = [SettingsDocument(), SettingsDocument(), SettingsDocument()]
    private var pageScrolls: [NSScrollView] = []
    private let path = SettingsPathControl()
    private let changeFolder = NSButton(title: "更改…", target: nil, action: nil)
    private let qualityMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private let concurrencyMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sessionLabel = NSTextField(labelWithString: "")
    private let sessionButton = NSButton(title: "", target: nil, action: nil)
    private let platformMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private let clearSessionButton = NSButton(title: "清除会话", target: nil, action: nil)
    private let checkButton = NSButton(title: "检查下载组件…", target: nil, action: nil)
    private var window: NSWindow?
    private var folder: URL?
    private var connectedPlatforms: Set<DownloadPlatform> = []
    private var setFolder: ((URL) -> Void)?
    private var setQuality: ((DownloadQuality) -> Void)?
    private var setConcurrency: ((Int) -> Void)?
    private var logIn: ((DownloadPlatform) -> Void)?
    private var logOut: ((DownloadPlatform) -> Void)?
    private var checkComponents: (() -> Void)?

    func show(folder: URL, quality: DownloadQuality, connectedPlatforms: Set<DownloadPlatform>,
              maxConcurrentDownloads: Int = DownloadConcurrency.defaultLimit,
              onFolder: @escaping (URL) -> Void, onQuality: @escaping (DownloadQuality) -> Void,
              onConcurrency: @escaping (Int) -> Void = { _ in },
              onLogin: @escaping (DownloadPlatform) -> Void, onLogout: @escaping (DownloadPlatform) -> Void, onComponents: @escaping () -> Void) {
        setFolder = onFolder
        setQuality = onQuality
        setConcurrency = onConcurrency
        logIn = onLogin
        logOut = onLogout
        checkComponents = onComponents
        if window == nil { makeWindow() }
        refresh(folder: folder, quality: quality, connectedPlatforms: connectedPlatforms, maxConcurrentDownloads: maxConcurrentDownloads)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func refresh(folder: URL, quality: DownloadQuality, connectedPlatforms: Set<DownloadPlatform>,
                 maxConcurrentDownloads: Int = DownloadConcurrency.defaultLimit) {
        self.folder = folder
        self.connectedPlatforms = connectedPlatforms
        path.url = folder
        path.toolTip = folder.path
        qualityMenu.selectItem(withTitle: quality.title)
        concurrencyMenu.selectItem(withTag: maxConcurrentDownloads)
        refreshSession()
    }

    private var selectedPlatform: DownloadPlatform {
        let i = platformMenu.indexOfSelectedItem
        return DownloadPlatform.allCases.indices.contains(i) ? DownloadPlatform.allCases[i] : .youtube
    }

    private func refreshSession() {
        let connected = connectedPlatforms.contains(selectedPlatform)
        sessionLabel.stringValue = connected ? "已连接网页会话" : "尚未连接网页会话"
        sessionButton.title = connected ? "重新登录或验证…" : "登录或验证…"
        clearSessionButton.isEnabled = connected
    }

    func selectAccounts() {
        sidebar.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    }

    func dismiss() {
        if let panel = window?.attachedSheet as? NSOpenPanel { panel.cancel(nil) }
        window?.close()
    }

    private func makeWindow() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 578),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        win.title = "设置"
        win.subtitle = "下载"
        win.minSize = NSSize(width: 690, height: 400)
        win.toolbarStyle = .unified
        win.toolbar = NSToolbar(identifier: "CunpianPreferences")
        win.titlebarAppearsTransparent = true
        win.titlebarSeparatorStyle = .none
        win.backgroundColor = .textBackgroundColor
        win.setFrame(NSRect(x: 0, y: 0, width: 940, height: 630), display: false)
        win.isReleasedWhenClosed = false
        window = win
        guard let content = win.contentView else { return }

        let rail = NSVisualEffectView()
        rail.material = .sidebar
        rail.blendingMode = .behindWindow
        rail.state = .followsWindowActiveState
        let navScroller = NSScrollView()
        navScroller.drawsBackground = false
        navScroller.automaticallyAdjustsContentInsets = false
        navScroller.documentView = sidebar
        sidebar.headerView = nil
        sidebar.style = .sourceList
        sidebar.backgroundColor = .clear
        sidebar.rowHeight = 54
        sidebar.intercellSpacing = .zero
        sidebar.usesAutomaticRowHeights = false
        sidebar.allowsEmptySelection = false
        sidebar.setAccessibilityLabel("设置栏目")
        sidebar.setAccessibilityIdentifier("preferences.sections")
        let column = NSTableColumn(identifier: .init("section"))
        column.isEditable = false
        sidebar.addTableColumn(column)
        sidebar.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        sidebar.dataSource = self
        sidebar.delegate = self
        rail.addSubview(navScroller)
        let divider = NSBox()
        divider.boxType = .separator
        let pageHost = NSView()
        for view in [rail, divider, pageHost] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        navScroller.translatesAutoresizingMaskIntoConstraints = false
        let railWidth = rail.widthAnchor.constraint(equalTo: content.widthAnchor, multiplier: 260 / 940)
        NSLayoutConstraint.activate([
            rail.leadingAnchor.constraint(equalTo: content.leadingAnchor), rail.topAnchor.constraint(equalTo: content.topAnchor), rail.bottomAnchor.constraint(equalTo: content.bottomAnchor), railWidth,
            navScroller.topAnchor.constraint(equalTo: rail.topAnchor, constant: 52), navScroller.leadingAnchor.constraint(equalTo: rail.leadingAnchor),
            navScroller.trailingAnchor.constraint(equalTo: rail.trailingAnchor), navScroller.bottomAnchor.constraint(equalTo: rail.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: rail.trailingAnchor), divider.widthAnchor.constraint(equalToConstant: 1), divider.topAnchor.constraint(equalTo: content.topAnchor), divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            pageHost.leadingAnchor.constraint(equalTo: divider.trailingAnchor), pageHost.topAnchor.constraint(equalTo: content.topAnchor, constant: 52),
            pageHost.trailingAnchor.constraint(equalTo: content.trailingAnchor), pageHost.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        let pageIDs = ["download", "accounts", "components"]
        for (index, document) in documents.enumerated() {
            let scroll = NSScrollView()
            scroll.automaticallyAdjustsContentInsets = false
            scroll.drawsBackground = true
            scroll.backgroundColor = .textBackgroundColor
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = document
            scroll.isHidden = index != 0
            scroll.setAccessibilityIdentifier("preferences.page.\(pageIDs[index])")
            scroll.setAccessibilityLabel(sectionNames[index])
            scroll.translatesAutoresizingMaskIntoConstraints = false
            document.translatesAutoresizingMaskIntoConstraints = false
            pageHost.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor), scroll.topAnchor.constraint(equalTo: pageHost.topAnchor),
                scroll.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: pageHost.bottomAnchor),
                document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
            ])
            pageScrolls.append(scroll)
        }
        buildForm()
        sidebar.reloadData()
        sidebar.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        win.center()
    }

    private func buildForm() {
        func heading(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .boldSystemFont(ofSize: 13)
            field.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
            return field
        }
        func note(_ text: String) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = .systemFont(ofSize: 12)
            field.textColor = .secondaryLabelColor
            return field
        }
        func button(_ item: NSButton, _ action: Selector) {
            item.bezelStyle = .rounded
            item.controlSize = .regular
            item.target = self
            item.action = action
            item.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        button(changeFolder, #selector(chooseFolder))
        button(sessionButton, #selector(toggleSignIn))
        button(clearSessionButton, #selector(clearSession))
        button(checkButton, #selector(runComponentCheck))
        changeFolder.setAccessibilityIdentifier("preferences.folder")
        sessionButton.setAccessibilityIdentifier("preferences.session")
        clearSessionButton.setAccessibilityIdentifier("preferences.clearSession")
        platformMenu.addItems(withTitles: DownloadPlatform.allCases.map(\.title))
        platformMenu.target = self
        platformMenu.action = #selector(choosePlatform)
        platformMenu.setAccessibilityIdentifier("preferences.platform")
        platformMenu.setAccessibilityLabel("登录网站")
        checkButton.setAccessibilityIdentifier("preferences.components")
        path.pathStyle = .standard
        path.isEditable = false
        (path.cell as? NSPathCell)?.isBordered = false
        path.cell?.lineBreakMode = .byTruncatingMiddle
        path.setContentHuggingPriority(.defaultLow, for: .horizontal)
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        changeFolder.setContentHuggingPriority(.required, for: .horizontal)
        path.setAccessibilityLabel("当前保存位置")
        qualityMenu.addItems(withTitles: DownloadQuality.allCases.map(\.title))
        qualityMenu.target = self
        qualityMenu.action = #selector(chooseQuality)
        qualityMenu.setAccessibilityIdentifier("preferences.quality")
        qualityMenu.setAccessibilityLabel("默认画质")
        for limit in DownloadConcurrency.limits {
            concurrencyMenu.addItem(withTitle: "\(limit) 个")
            concurrencyMenu.lastItem?.tag = limit
        }
        concurrencyMenu.target = self
        concurrencyMenu.action = #selector(chooseConcurrency)
        concurrencyMenu.setAccessibilityIdentifier("preferences.concurrency")
        concurrencyMenu.setAccessibilityLabel("同时下载数量")
        let downloads = heading(sectionNames[0]), account = heading(sectionNames[1]), tools = heading(sectionNames[2])
        let locationLabel = NSTextField(labelWithString: "保存位置")
        let qualityLabel = NSTextField(labelWithString: "默认画质")
        let applyNote = note("保存位置和画质仅用于之后添加的任务。")
        let concurrencyLabel = NSTextField(labelWithString: "同时下载")
        let concurrencyNote = note("用于下载队列。调低后，已开始的任务会继续；网页窗口中的下载单独进行。")
        let accountNote = note("会话保存在本机，下次打开会自动恢复，并同步网页更新。清除会话会删除本站的登录资料；网站要求重新验证时仍需登录。")
        let toolsNote = note("查看已安装的组件版本，并查询 yt-dlp 的最新稳定版。")
        let pageContents: [[NSView]] = [
            [downloads, locationLabel, path, changeFolder, qualityLabel, qualityMenu, applyNote,
             concurrencyLabel, concurrencyMenu, concurrencyNote],
            [account, platformMenu, sessionLabel, sessionButton, clearSessionButton, accountNote],
            [tools, checkButton, toolsNote]
        ]
        for (index, views) in pageContents.enumerated() {
            for view in views {
                view.translatesAutoresizingMaskIntoConstraints = false
                documents[index].addSubview(view)
            }
        }
        func left(_ v: NSView, _ inset: CGFloat = 43) -> NSLayoutConstraint { v.leadingAnchor.constraint(equalTo: v.superview!.leadingAnchor, constant: inset) }
        func right(_ v: NSView) -> NSLayoutConstraint { v.trailingAnchor.constraint(equalTo: v.superview!.trailingAnchor, constant: -20) }
        NSLayoutConstraint.activate([
            left(downloads, 19), downloads.topAnchor.constraint(equalTo: documents[0].topAnchor, constant: 20),
            left(locationLabel), locationLabel.topAnchor.constraint(equalTo: downloads.bottomAnchor, constant: 15),
            path.leadingAnchor.constraint(equalTo: locationLabel.trailingAnchor, constant: 15), path.centerYAnchor.constraint(equalTo: locationLabel.centerYAnchor),
            path.trailingAnchor.constraint(equalTo: changeFolder.leadingAnchor, constant: -10), right(changeFolder), changeFolder.centerYAnchor.constraint(equalTo: locationLabel.centerYAnchor),
            left(qualityLabel), qualityLabel.topAnchor.constraint(equalTo: locationLabel.bottomAnchor, constant: 18),
            right(qualityMenu), qualityMenu.centerYAnchor.constraint(equalTo: qualityLabel.centerYAnchor),
            left(applyNote), right(applyNote), applyNote.topAnchor.constraint(equalTo: qualityLabel.bottomAnchor, constant: 12),
            left(concurrencyLabel), concurrencyLabel.topAnchor.constraint(equalTo: applyNote.bottomAnchor, constant: 20),
            right(concurrencyMenu), concurrencyMenu.centerYAnchor.constraint(equalTo: concurrencyLabel.centerYAnchor),
            concurrencyMenu.leadingAnchor.constraint(greaterThanOrEqualTo: concurrencyLabel.trailingAnchor, constant: 15),
            left(concurrencyNote), right(concurrencyNote), concurrencyNote.topAnchor.constraint(equalTo: concurrencyLabel.bottomAnchor, constant: 12),
            documents[0].bottomAnchor.constraint(equalTo: concurrencyNote.bottomAnchor, constant: 24),
            left(account, 19), account.topAnchor.constraint(equalTo: documents[1].topAnchor, constant: 20),
            left(platformMenu), platformMenu.topAnchor.constraint(equalTo: account.bottomAnchor, constant: 15),
            right(sessionButton), sessionButton.centerYAnchor.constraint(equalTo: platformMenu.centerYAnchor),
            platformMenu.trailingAnchor.constraint(lessThanOrEqualTo: sessionButton.leadingAnchor, constant: -12),
            left(sessionLabel), sessionLabel.topAnchor.constraint(equalTo: platformMenu.bottomAnchor, constant: 16),
            right(clearSessionButton), clearSessionButton.centerYAnchor.constraint(equalTo: sessionLabel.centerYAnchor),
            sessionLabel.trailingAnchor.constraint(lessThanOrEqualTo: clearSessionButton.leadingAnchor, constant: -12),
            left(accountNote), right(accountNote), accountNote.topAnchor.constraint(equalTo: clearSessionButton.bottomAnchor, constant: 12),
            documents[1].bottomAnchor.constraint(equalTo: accountNote.bottomAnchor, constant: 24),
            left(tools, 19), tools.topAnchor.constraint(equalTo: documents[2].topAnchor, constant: 20),
            left(toolsNote), right(toolsNote), toolsNote.topAnchor.constraint(equalTo: tools.bottomAnchor, constant: 15),
            left(checkButton), checkButton.topAnchor.constraint(equalTo: toolsNote.bottomAnchor, constant: 18),
            checkButton.trailingAnchor.constraint(lessThanOrEqualTo: documents[2].trailingAnchor, constant: -20),
            documents[2].bottomAnchor.constraint(equalTo: checkButton.bottomAnchor, constant: 24)
        ])
        locationLabel.setContentHuggingPriority(.required, for: .horizontal)
        locationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { sectionNames.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 7
        badge.layer?.backgroundColor = sectionColors[row].cgColor
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: sectionSymbols[row], accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        icon.contentTintColor = .white
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        let label = NSTextField(labelWithString: sectionNames[row])
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        cell.textField = label
        for view in [badge, label] { view.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(view) }
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 32), badge.heightAnchor.constraint(equalToConstant: 32),
            badge.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6), badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor), icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8), label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = sidebar.selectedRow
        guard pageScrolls.indices.contains(row) else { return }
        window?.subtitle = sectionNames[row]
        for (index, scroll) in pageScrolls.enumerated() { scroll.isHidden = index != row }
        // Keep focus in the sidebar so arrow keys can continue switching pages.
        // Hidden pages must not retain keyboard focus or enter the tab sequence.
        window?.makeFirstResponder(sidebar)
        window?.recalculateKeyViewLoop()
        let firstControls: [NSView] = [changeFolder, platformMenu, checkButton]
        sidebar.nextKeyView = firstControls[row]
    }

    @objc private func chooseFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = "选择"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let selected = panel.url else { return }
            self.folder = selected
            self.path.url = selected
            self.path.toolTip = selected.path
            self.setFolder?(selected)
        }
    }

    @objc private func chooseQuality() {
        let index = qualityMenu.indexOfSelectedItem
        guard DownloadQuality.allCases.indices.contains(index) else { return }
        setQuality?(DownloadQuality.allCases[index])
    }

    @objc private func chooseConcurrency() {
        guard let limit = concurrencyMenu.selectedItem?.tag, DownloadConcurrency.limits.contains(limit) else { return }
        setConcurrency?(limit)
    }

    @objc private func choosePlatform() { refreshSession() }
    @objc private func toggleSignIn() { logIn?(selectedPlatform) }
    @objc private func clearSession() { logOut?(selectedPlatform) }
    @objc private func runComponentCheck() { checkComponents?() }
}
