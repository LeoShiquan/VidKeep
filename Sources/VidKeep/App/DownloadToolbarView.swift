import AppKit

enum DownloadListFilter: Int, CaseIterable {
    case all, active, attention, completed
    var title: String {
        switch self { case .all: return "全部"; case .active: return "进行中"; case .attention: return "待处理"; case .completed: return "已完成" }
    }
    func includes(_ status: DownloadQueue.Status) -> Bool {
        switch self {
        case .all: return true
        case .active: return [.queued, .running, .pausing, .cancelling, .finalizing].contains(status)
        case .attention: return [.paused, .failed, .needsLogin, .cancelled].contains(status)
        case .completed: return status == .completed
        }
    }
}

/// Visible actions and status filtering without owning any download or clipboard state.
final class DownloadToolbarView: NSView {
    let searchField = NSSearchField()
    var onAdd: (() -> Void)?
    var onPaste: (() -> Void)?
    var onToggleAll: (() -> Void)?
    var onSettings: (() -> Void)?
    var onFilter: (() -> Void)?
    private let filters = NSSegmentedControl()
    private let toggle = NSButton()
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let noticeBox = NSStackView()
    private let heading = NSTextField(labelWithString: "下载")
    private let count = NSTextField(labelWithString: "")
    var selectedFilter: DownloadListFilter {
        get { DownloadListFilter(rawValue: filters.selectedSegment) ?? .all }
        set { filters.selectedSegment = newValue.rawValue }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let add = button("添加链接", "plus", #selector(addLink))
        add.bezelColor = .controlAccentColor
        add.setAccessibilityIdentifier("queue.add")
        let paste = button("粘贴下载", "doc.on.clipboard", #selector(pasteLink))
        paste.toolTip = "从剪贴板添加视频链接（⌘V）"
        paste.setAccessibilityIdentifier("queue.paste")
        let settings = button("设置", "gearshape", #selector(settingsAction))
        settings.setAccessibilityIdentifier("queue.settings")
        toggle.bezelStyle = .rounded; toggle.target = self; toggle.action = #selector(toggleAll)
        toggle.setAccessibilityIdentifier("queue.toggleAll")
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        heading.font = .systemFont(ofSize: 22, weight: .bold)
        count.font = .systemFont(ofSize: 12)
        count.textColor = .secondaryLabelColor
        let titleGroup = NSStackView(views: [heading, count])
        titleGroup.orientation = .horizontal; titleGroup.alignment = .firstBaseline; titleGroup.spacing = 9
        let top = NSStackView(views: [titleGroup, NSView(), paste, add, toggle, settings])
        top.orientation = .horizontal; top.spacing = 10; top.alignment = .centerY
        filters.segmentCount = DownloadListFilter.allCases.count
        filters.trackingMode = .selectOne
        filters.segmentStyle = .rounded
        filters.selectedSegment = 0
        filters.target = self; filters.action = #selector(changeFilter)
        filters.setAccessibilityLabel("筛选下载状态")
        filters.setAccessibilityIdentifier("queue.filters")
        for item in DownloadListFilter.allCases { filters.setLabel(item.title, forSegment: item.rawValue) }
        searchField.placeholderString = "搜索标题或网站"
        searchField.setAccessibilityLabel("搜索下载")
        searchField.setAccessibilityIdentifier("queue.search")
        searchField.sendsSearchStringImmediately = true
        let second = NSStackView(views: [filters, NSView(), searchField])
        second.orientation = .horizontal; second.spacing = 14; second.alignment = .centerY
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 250).isActive = true
        let searchWidth = searchField.widthAnchor.constraint(equalToConstant: 220)
        searchWidth.priority = .defaultHigh; searchWidth.isActive = true
        notice.font = .systemFont(ofSize: 12)
        notice.maximumNumberOfLines = 3
        notice.lineBreakMode = .byWordWrapping
        notice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notice.setAccessibilityIdentifier("queue.notice")
        noticeBox.orientation = .horizontal
        noticeBox.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        noticeBox.wantsLayer = true; noticeBox.layer?.cornerRadius = 6
        noticeBox.addArrangedSubview(notice)
        noticeBox.isHidden = true
        let stack = NSStackView(views: [top, second, noticeBox])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            top.widthAnchor.constraint(equalTo: stack.widthAnchor), second.widthAnchor.constraint(equalTo: stack.widthAnchor),
            noticeBox.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }
    required init?(coder: NSCoder) { nil }

    private func button(_ title: String, _ symbol: String, _ selector: Selector) -> NSButton {
        let result = NSButton(title: title, target: self, action: selector)
        result.bezelStyle = .rounded
        result.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        result.imagePosition = .imageLeading
        result.setContentHuggingPriority(.required, for: .horizontal)
        return result
    }

    func update(jobs: [DownloadQueue.Job], canPause: Bool, canResume: Bool, noticeText: String?, isError: Bool) {
        count.stringValue = jobs.isEmpty ? "" : "\(jobs.count) 个任务"
        for item in DownloadListFilter.allCases {
            let total = jobs.filter { item.includes($0.status) }.count
            filters.setLabel("\(item.title) \(total)", forSegment: item.rawValue)
        }
        toggle.title = canPause ? "暂停全部" : "继续全部"
        toggle.image = NSImage(systemSymbolName: canPause ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        toggle.imagePosition = .imageLeading
        toggle.isEnabled = canPause || canResume
        toggle.toolTip = canPause ? "暂停正在下载和排队的任务" : "继续已暂停的下载"
        let message = noticeText ?? ""
        let changed = message != notice.stringValue
        notice.stringValue = message
        notice.textColor = isError ? .systemRed : .secondaryLabelColor
        noticeBox.layer?.backgroundColor = (isError ? NSColor.systemRed.withAlphaComponent(0.07) : NSColor.controlAccentColor.withAlphaComponent(0.07)).cgColor
        noticeBox.isHidden = message.isEmpty
        if changed, !message.isEmpty, window?.isVisible == true {
            NSAccessibility.post(element: notice, notification: .announcementRequested,
                                 userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }
    @objc private func addLink() { onAdd?() }
    @objc private func pasteLink() { onPaste?() }
    @objc private func toggleAll() { onToggleAll?() }
    @objc private func settingsAction() { onSettings?() }
    @objc private func changeFilter() { onFilter?() }
}
