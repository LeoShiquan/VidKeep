import AppKit

struct DownloadRowPresentation {
    enum State { case queued, running, paused, finished, failed, login, web, working }

    let title: String
    let detail: String
    var progress: Double? = nil
    let state: State
    var thumbnail: NSImage? = nil
    var source: String = ""
}

final class JobRowView: NSView {
    var onPrimary: (() -> Void)?
    var onCancel: (() -> Void)? { didSet { cancel.isHidden = onCancel == nil } }
    var onReveal: (() -> Void)? { didSet { reveal.isHidden = onReveal == nil || displayedState != .finished } }
    var onSelect: (() -> Void)?
    var onContext: (() -> NSMenu?)? { didSet { options.isHidden = onContext == nil } }
    var selected = false {
        didSet {
            if selected != oldValue {
                setAccessibilitySelected(selected)
                needsDisplay = true
            }
        }
    }

    private let title = NSTextField(labelWithString: "")
    private let source = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let action = NSButton()
    private let cancel = NSButton()
    private let reveal = NSButton()
    private let options = NSButton()
    private let progress = NSProgressIndicator()
    private var thumbnail: NSImage?
    private var displayedState: DownloadRowPresentation.State?

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 112) }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor
        source.font = .systemFont(ofSize: 11)
        source.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 12, weight: .medium)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .left
        for label in [title, source, detail] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        for (button, selector) in [(action, #selector(activate)), (cancel, #selector(stopOrRemove)),
                                   (reveal, #selector(showInFinder)), (options, #selector(showMenu))] {
            button.bezelStyle = .rounded
            button.isBordered = button === action
            button.imagePosition = button === action ? .imageLeading : .imageOnly
            button.contentTintColor = .controlAccentColor
            button.focusRingType = .default
            button.translatesAutoresizingMaskIntoConstraints = false
            button.target = self; button.action = selector
            addSubview(button)
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
            button.widthAnchor.constraint(equalToConstant: button === action ? 108 : 28).isActive = true
        }
        setIcon(reveal, "folder", "在访达中显示")
        setIcon(options, "ellipsis", "更多操作")
        cancel.isHidden = true; options.isHidden = true; reveal.isHidden = true
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.style = .bar; progress.controlSize = .small
        progress.isIndeterminate = false; progress.minValue = 0; progress.maxValue = 1
        progress.isHidden = true
        progress.setAccessibilityLabel("任务进度")
        addSubview(progress)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 124),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            title.trailingAnchor.constraint(equalTo: action.leadingAnchor, constant: -16),
            source.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            source.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            source.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            action.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            action.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            cancel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            cancel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            options.trailingAnchor.constraint(equalTo: cancel.leadingAnchor, constant: -4),
            options.bottomAnchor.constraint(equalTo: cancel.bottomAnchor),
            reveal.trailingAnchor.constraint(equalTo: options.leadingAnchor, constant: -4),
            reveal.centerYAnchor.constraint(equalTo: options.centerYAnchor),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            detail.topAnchor.constraint(equalTo: source.bottomAnchor, constant: 8),
            progress.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            progress.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ item: DownloadRowPresentation) {
        title.stringValue = item.title
        title.toolTip = item.title
        source.stringValue = item.source
        source.toolTip = item.source
        detail.stringValue = item.detail
        detail.toolTip = item.detail
        detail.textColor = [.failed, .login].contains(item.state) ? .systemRed : .secondaryLabelColor
        if thumbnail !== item.thumbnail { thumbnail = item.thumbnail; needsDisplay = true }
        if item.state == .running, let fraction = item.progress, fraction.isFinite {
            if progress.isIndeterminate { progress.stopAnimation(nil); progress.isIndeterminate = false }
            progress.doubleValue = min(1, max(0, fraction))
            progress.isHidden = false
        } else if item.state == .running || item.state == .working {
            if !progress.isIndeterminate || progress.isHidden {
                progress.isIndeterminate = true
                progress.isHidden = false
                progress.startAnimation(nil)
            }
        } else {
            if progress.isIndeterminate { progress.stopAnimation(nil) }
            progress.isHidden = true
        }
        setAccessibilityLabel([item.title, item.source, item.detail].filter { !$0.isEmpty }.joined(separator: "，"))
        guard displayedState != item.state else { return }
        displayedState = item.state
        reveal.isHidden = onReveal == nil || item.state != .finished
        let symbol: String
        let name: String
        switch item.state {
        case .queued: (symbol, name) = ("pause.fill", "暂停排队")
        case .running: (symbol, name) = ("pause.fill", "暂停下载")
        case .paused: (symbol, name) = ("play.fill", "继续下载")
        case .finished: (symbol, name) = ("play.fill", "打开文件")
        case .failed: (symbol, name) = ("arrow.clockwise", "重试")
        case .login: (symbol, name) = ("person.crop.circle", "登录后重试")
        case .web: (symbol, name) = ("globe", "在网页中下载")
        case .working: (symbol, name) = ("hourglass", "正在处理")
        }
        setIcon(action, symbol, name)
        action.isEnabled = item.state != .working
        let cancelTitle: String
        switch item.state {
        case .queued, .running, .paused: cancelTitle = "取消下载"
        default: cancelTitle = "移除任务"
        }
        setIcon(cancel, "xmark.circle.fill", cancelTitle)
        cancel.isEnabled = item.state != .working
    }

    private func setIcon(_ button: NSButton, _ symbol: String, _ name: String) {
        button.title = button === action ? name : ""
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        button.toolTip = name
        button.setAccessibilityLabel(name)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
        NSColor.controlBackgroundColor.setFill(); card.fill()
        (selected ? NSColor.controlAccentColor : NSColor.separatorColor.withAlphaComponent(0.5)).setStroke()
        card.lineWidth = selected ? 2 : 0.5; card.stroke()
        let preview = NSRect(x: 14, y: bounds.midY - 33, width: 96, height: 66)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: preview, xRadius: 5, yRadius: 5).addClip()
        NSColor.quaternaryLabelColor.withAlphaComponent(0.2).setFill(); preview.fill()
        if let image = thumbnail, image.size.width > 0, image.size.height > 0 {
            let scale = max(preview.width / image.size.width, preview.height / image.size.height)
            let w = preview.width / scale, h = preview.height / scale
            let crop = NSRect(x: (image.size.width - w) / 2, y: (image.size.height - h) / 2, width: w, height: h)
            image.draw(in: preview, from: crop, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else if let image = NSImage(systemSymbolName: "play.rectangle", accessibilityDescription: nil) {
            image.draw(in: NSRect(x: preview.midX - 18, y: preview.midY - 14, width: 36, height: 28),
                       from: .zero, operation: .sourceOver, fraction: 0.55)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSTextField || hit is NSProgressIndicator ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
        window?.makeFirstResponder(self)
        if event.clickCount == 2, action.isEnabled { onPrimary?() }
    }

    override func keyDown(with event: NSEvent) {
        if [36, 76, 49].contains(event.keyCode), action.isEnabled { activate() }
        else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { onSelect?(); return onContext?() }
    @objc private func activate() { onSelect?(); onPrimary?() }
    @objc private func stopOrRemove() { onSelect?(); onCancel?() }
    @objc private func showInFinder() { onSelect?(); onReveal?() }
    @objc private func showMenu() {
        onSelect?()
        onContext?()?.popUp(positioning: nil, at: NSPoint(x: options.frame.minX, y: options.frame.minY), in: self)
    }
}

final class DownloadDropView: NSView {
    override var acceptsFirstResponder: Bool { true }
    var onURLs: (([URL]) -> Void)?
    var onPaste: (() -> Void)?
    var showsEmpty = true {
        didSet { emptyContent.isHidden = !showsEmpty }
    }

    private let emblem = NSImageView()
    private let emptyContent = NSStackView()
    private var dragHighlighted = false {
        didSet {
            if oldValue != dragHighlighted {
                layer?.borderColor = NSColor.controlAccentColor.cgColor
                layer?.borderWidth = dragHighlighted ? 2 : 0
            }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.URL, .string])
        wantsLayer = true
        layer?.cornerRadius = 6
        emblem.image = NSImage(systemSymbolName: "arrow.down.doc", accessibilityDescription: nil)
        emblem.symbolConfiguration = .init(pointSize: 44, weight: .light)
        emblem.imageScaling = .scaleProportionallyUpOrDown
        emblem.contentTintColor = .tertiaryLabelColor
        emblem.setAccessibilityElement(false)
        let title = NSTextField(labelWithString: "添加你的第一个下载")
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        let hint = NSTextField(labelWithString: "拖入视频链接，或按 ⌘V 粘贴下载")
        hint.font = .systemFont(ofSize: 13); hint.textColor = .secondaryLabelColor
        let historyHint = NSTextField(labelWithString: "已经保存的视频可在「历史记录」中查看")
        historyHint.font = .systemFont(ofSize: 12); historyHint.textColor = .secondaryLabelColor
        emptyContent.orientation = .vertical; emptyContent.alignment = .centerX; emptyContent.spacing = 12
        emptyContent.translatesAutoresizingMaskIntoConstraints = false
        for item in [emblem, title, hint, historyHint] { emptyContent.addArrangedSubview(item) }
        addSubview(emptyContent)
        NSLayoutConstraint.activate([
            emptyContent.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyContent.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 45),
            emblem.widthAnchor.constraint(equalToConstant: 56), emblem.heightAnchor.constraint(equalToConstant: 56)
        ])
        toolTip = "将视频链接拖到这里，或按 ⌘V 粘贴。"
        setAccessibilityLabel("下载列表")
        setAccessibilityHelp("可以拖入视频链接，也可以使用上方的添加链接或粘贴下载按钮。")
    }

    required init?(coder: NSCoder) { nil }

    private func links(from sender: NSDraggingInfo) -> [URL]? {
        let parts = sender.draggingPasteboard.pasteboardItems?.compactMap { item in
            item.string(forType: .URL) ?? item.string(forType: .string)
        } ?? []
        return try? LinkInput.parse(parts.joined(separator: "\n"))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragHighlighted = links(from: sender) != nil
        return dragHighlighted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { dragHighlighted = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { dragHighlighted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dragHighlighted = false
        guard let urls = links(from: sender), let onURLs else { return false }
        onURLs(urls)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if showsEmpty, event.clickCount == 2 { onPaste?() }
    }

}
