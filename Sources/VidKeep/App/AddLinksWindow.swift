import AppKit
import UniformTypeIdentifiers

final class AddLinksWindow: NSObject, NSTextViewDelegate {
    private let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 224),
                                styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    private let editor = NSTextView(frame: .zero)
    private let instruction = NSTextField(labelWithString: "")
    private let errorLabel = NSTextField(labelWithString: "")
    private let openButton = NSButton(title: "打开", target: nil, action: nil)
    private var onAdd: (([URL]) -> Void)?
    private var singleLink = false
    private let defaults: UserDefaults
    private let clipboardText: () -> String
    private lazy var downloadPanel = DownloadOptionsPanel(defaults: defaults, clipboardText: clipboardText)

    override convenience init() {
        self.init(defaults: .standard, clipboardText: {
            NSPasteboard.general.string(forType: .string) ?? NSPasteboard.general.string(forType: .URL) ?? ""
        })
    }

    init(defaults: UserDefaults, clipboardText: @escaping () -> String) {
        self.defaults = defaults
        self.clipboardText = clipboardText
        super.init()
        sheet.title = "打开链接"
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.isReleasedWhenClosed = false
        let base = NSView()
        sheet.contentView = base

        let label = NSTextField(labelWithString: "链接地址：")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.usesFindPanel = false
        editor.allowsUndo = true
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.font = .systemFont(ofSize: 13)
        editor.textContainerInset = NSSize(width: 3, height: 4)
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.textContainer?.widthTracksTextView = true
        editor.autoresizingMask = [.width]
        editor.delegate = self
        editor.setAccessibilityLabel("链接地址")
        editor.setAccessibilityIdentifier("openLinks.links")
        editor.setAccessibilityHelp("可直接粘贴分享文案，多条链接用空格或换行分隔。按 Command 和回车可添加。")
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = editor
        let pasteButton = NSButton(title: "粘贴链接", target: self, action: #selector(pasteLinks))
        pasteButton.setAccessibilityLabel("从剪贴板粘贴链接")
        pasteButton.setAccessibilityIdentifier("openLinks.paste")
        let importButton = NSButton(title: "导入文件…", target: self, action: #selector(importLinks))
        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        openButton.target = self
        openButton.action = #selector(submit)
        openButton.setAccessibilityIdentifier("openLinks.submit")
        openButton.keyEquivalent = "\r"
        for b in [pasteButton, importButton, cancelButton, openButton] { b.bezelStyle = .rounded }
        errorLabel.font = .systemFont(ofSize: 12)
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.setAccessibilityIdentifier("openLinks.summary")
        errorLabel.isHidden = true
        for v in [instruction, label, scroll, errorLabel, pasteButton, importButton, cancelButton, openButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            base.addSubview(v)
        }
        NSLayoutConstraint.activate([
            instruction.leadingAnchor.constraint(equalTo: base.leadingAnchor, constant: 20),
            instruction.topAnchor.constraint(equalTo: base.topAnchor, constant: 9),
            label.leadingAnchor.constraint(equalTo: instruction.leadingAnchor),
            label.topAnchor.constraint(equalTo: base.topAnchor, constant: 33),
            scroll.leadingAnchor.constraint(equalTo: base.leadingAnchor, constant: 88),
            scroll.trailingAnchor.constraint(equalTo: base.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: base.topAnchor, constant: 34),
            scroll.bottomAnchor.constraint(equalTo: base.bottomAnchor, constant: -82),
            errorLabel.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            errorLabel.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor),
            errorLabel.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 3),
            pasteButton.leadingAnchor.constraint(equalTo: instruction.leadingAnchor),
            pasteButton.centerYAnchor.constraint(equalTo: importButton.centerYAnchor),
            importButton.leadingAnchor.constraint(equalTo: pasteButton.trailingAnchor, constant: 10),
            importButton.bottomAnchor.constraint(equalTo: base.bottomAnchor, constant: -20),
            openButton.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            openButton.widthAnchor.constraint(equalToConstant: 84),
            openButton.centerYAnchor.constraint(equalTo: importButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: openButton.leadingAnchor, constant: -12),
            cancelButton.widthAnchor.constraint(equalTo: openButton.widthAnchor),
            cancelButton.centerYAnchor.constraint(equalTo: openButton.centerYAnchor)
        ])
        sheet.initialFirstResponder = editor
    }

    func show(attachedTo parent: NSWindow, initialText: String = "", singleLink: Bool = false,
              onAdd: @escaping ([URL]) -> Void) {
        guard sheet.sheetParent == nil else { sheet.makeKey(); return }
        guard !downloadPanel.isPresented else { downloadPanel.focus(); return }
        self.singleLink = singleLink
        self.onAdd = onAdd
        instruction.stringValue = singleLink ? "填写网页链接，或粘贴这条视频的分享文案" : "粘贴链接或分享文案，自动识别并去除重复链接"
        editor.setAccessibilityHelp(singleLink ? "输入一个视频网页地址。" : "每条链接以空格或换行分隔。按 Command 和回车可添加。")
        editor.string = initialText
        editor.undoManager?.removeAllActions()
        editor.setSelectedRange(NSRange(location: (initialText as NSString).length, length: 0))
        update()
        parent.beginSheet(sheet)
        sheet.makeFirstResponder(editor)
    }

    func showDownload(attachedTo parent: NSWindow, initialText: String = "",
                      onAdd: @escaping ([URL], DownloadMediaOptions, Bool) -> Void) {
        guard sheet.sheetParent == nil else { sheet.makeKey(); return }
        downloadPanel.show(attachedTo: parent, initialText: initialText, onAdd: onAdd)
    }

    func dismiss() {
        onAdd = nil
        if let parent = sheet.sheetParent { parent.endSheet(sheet) }
        downloadPanel.dismiss()
    }

    func textDidChange(_ notification: Notification) { update() }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
           NSApp.currentEvent?.modifierFlags.contains(.command) == true { submit(); return true }
        return false
    }

    private func update() {
        let empty = editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        do {
            let analysis = try LinkInput.analyze(editor.string)
            openButton.isEnabled = !singleLink || analysis.links.count == 1
            errorLabel.textColor = openButton.isEnabled ? .secondaryLabelColor : .systemRed
            errorLabel.stringValue = openButton.isEnabled ? analysis.summary : "网页窗口一次只能打开一个链接。"
            errorLabel.toolTip = errorLabel.stringValue
            errorLabel.isHidden = false
        } catch {
            openButton.isEnabled = false
            errorLabel.textColor = .systemRed
            errorLabel.stringValue = error.localizedDescription
            errorLabel.toolTip = error.localizedDescription
            errorLabel.isHidden = empty
        }
    }

    @objc private func pasteLinks() {
        let value = clipboardText()
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showError("剪贴板里没有文字链接。请先复制视频的分享链接。"); return
        }
        let prefix = editor.string.isEmpty || editor.string.last?.isWhitespace == true ? "" : "\n"
        editor.insertText(prefix + value, replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
        update()
        sheet.makeFirstResponder(editor)
    }

    private func showError(_ text: String) {
        errorLabel.textColor = .systemRed
        errorLabel.stringValue = text
        errorLabel.toolTip = text
        errorLabel.isHidden = false
        sheet.makeFirstResponder(editor)
    }

    @objc private func cancel() { dismiss() }

    @objc private func submit() {
        do {
            let urls = try LinkInput.parse(editor.string)
            guard !singleLink || urls.count == 1 else {
                showError("网页窗口一次只能打开一个链接，请保留一个地址。")
                return
            }
            let callback = onAdd
            dismiss()
            callback?(urls)
        } catch { showError(error.localizedDescription) }
    }

    @objc private func importLinks() {
        let panel = NSOpenPanel()
        panel.title = "导入链接文件"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.plainText, .text]
        panel.beginSheetModal(for: sheet) { [weak self] response in
            guard let self, response == .OK, let file = panel.url else { return }
            do {
                let resource = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard resource.isRegularFile == true, (resource.fileSize ?? 0) <= 1_048_576 else {
                    self.showError("请选择不超过 1 MB 的链接文本文件。"); return
                }
                var encoding = String.Encoding.utf8
                let content = try String(contentsOf: file, usedEncoding: &encoding)
                let text = self.editor.string
                let add = text.isEmpty || text.last?.isWhitespace == true ? content : "\n" + content
                self.editor.insertText(add, replacementRange: NSRange(location: (text as NSString).length, length: 0))
                self.update()
                self.sheet.makeFirstResponder(self.editor)
            } catch { self.showError("无法读取这个文本文件。请选择包含链接的文本文件。") }
        }
    }
}

private final class DownloadOptionsDocument: NSView {
    override var isFlipped: Bool { true }
}

/// The advanced download form is separate from the compact "open a website" sheet.
/// A submitted value is a snapshot: later edits cannot change an already queued task.
private final class DownloadOptionsPanel: NSObject, NSTextViewDelegate, NSTextFieldDelegate {
    private let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 510),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let scroll = NSScrollView()
    private let document = DownloadOptionsDocument()
    private let form = NSStackView()
    private let editor = NSTextView(frame: .zero)
    private let kind = NSPopUpButton()
    private let audioFormat = NSPopUpButton()
    private let subtitle = NSPopUpButton()
    private let customLanguage = NSTextField(string: "")
    private let automatic = NSButton(checkboxWithTitle: "也保存网站提供的自动字幕", target: nil, action: nil)
    private let playlist = NSButton(checkboxWithTitle: "读取播放列表并选择条目", target: nil, action: nil)
    private let clip = NSButton(checkboxWithTitle: "只保存指定片段", target: nil, action: nil)
    private let start = NSTextField(string: "00:00")
    private let end = NSTextField(string: "01:00")
    private let accurate = NSButton(checkboxWithTitle: "精准截取（会重新编码）", target: nil, action: nil)
    private let error = NSTextField(wrappingLabelWithString: "")
    private let linkSummary = NSTextField(wrappingLabelWithString: "")
    private let remember = NSButton(checkboxWithTitle: "记住下载类型、音频和字幕选项", target: nil, action: nil)
    private let defaults: UserDefaults
    private let clipboardText: () -> String
    private static let rememberedOptionsKey = "RememberedDownloadMediaOptionsV1"
    private let submitButton = NSButton(title: "加入下载", target: nil, action: nil)
    private var callback: (([URL], DownloadMediaOptions, Bool) -> Void)?
    private var audioRow = NSView()
    private var customRow = NSView()
    private let timeRow = NSView()
    private let audioNote = NSTextField(wrappingLabelWithString: "")
    private let subtitleNote = NSTextField(wrappingLabelWithString: "")
    private let clipNote = NSTextField(wrappingLabelWithString: "")
    private var closedClipForSubtitles = false
    private var lastAnalyzedLinks: String?

    var isPresented: Bool { sheet.sheetParent != nil }
    func focus() { sheet.makeKey() }

    init(defaults: UserDefaults, clipboardText: @escaping () -> String) {
        self.defaults = defaults
        self.clipboardText = clipboardText
        super.init()
        sheet.title = "添加下载"
        sheet.isReleasedWhenClosed = false
        sheet.minSize = NSSize(width: 560, height: 370)
        sheet.setAccessibilityIdentifier("downloadOptions.window")
        guard let base = sheet.contentView else { return }
        // Sheets derive their width from content constraints. Keep a readable,
        // consistent width while the scroll view accommodates longer options.
        base.widthAnchor.constraint(equalToConstant: 560).isActive = true
        let heading = NSTextField(labelWithString: "添加下载")
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        let instruction = note("粘贴视频链接或分享文案，自动识别并去重。")
        let header = stack([heading, instruction], vertical: true, spacing: 5)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = document
        scroll.setAccessibilityIdentifier("downloadOptions.form")
        form.orientation = .vertical
        form.alignment = .leading
        form.distribution = .fill
        form.spacing = 12
        form.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 8, right: 8)
        document.addSubview(form)
        for view in [header, scroll, document, form] { view.translatesAutoresizingMaskIntoConstraints = false }
        base.addSubview(header)
        base.addSubview(scroll)

        editor.isRichText = false
        editor.importsGraphics = false
        editor.usesFindPanel = false
        editor.allowsUndo = true
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.font = .systemFont(ofSize: 13)
        editor.textContainerInset = NSSize(width: 6, height: 5)
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.textContainer?.widthTracksTextView = true
        editor.autoresizingMask = [.width]
        editor.delegate = self
        editor.setAccessibilityLabel("视频或播放列表链接")
        editor.setAccessibilityIdentifier("downloadOptions.links")
        editor.setAccessibilityHelp("支持分享文案。多条链接用空格或换行分开，自动去除相同链接。Command 加回车提交。")
        let links = NSScrollView()
        links.borderType = .bezelBorder
        links.hasVerticalScroller = true
        links.autohidesScrollers = true
        links.documentView = editor
        links.heightAnchor.constraint(equalToConstant: 76).isActive = true
        let pasteButton = NSButton(title: "从剪贴板粘贴", target: self, action: #selector(pasteLinks))
        pasteButton.bezelStyle = .rounded
        pasteButton.setAccessibilityIdentifier("downloadOptions.paste")
        pasteButton.setContentHuggingPriority(.required, for: .horizontal)
        let linksHeading = stack([label("链接地址"), NSView(), pasteButton], vertical: false, spacing: 8)
        let linksBlock = stack([linksHeading, links, linkSummary], vertical: true, spacing: 6)
        for view in [linksHeading, links, linkSummary] { view.widthAnchor.constraint(equalTo: linksBlock.widthAnchor).isActive = true }
        configureNote(linkSummary, id: "linkSummary")
        linkSummary.setAccessibilityLabel("链接识别结果")
        addFullWidth(linksBlock)

        configure(playlist, id: "playlist", label: "读取播放列表并选择条目")
        playlist.toolTip = "只填写一个播放列表链接。读取后选择要下载的条目，再加入队列。"
        addFullWidth(playlist)
        addSeparator()
        kind.addItems(withTitles: DownloadMediaKind.allCases.map(\.title))
        configure(kind, id: "kind", label: "保存内容")
        addFullWidth(row("保存内容", kind))
        audioFormat.addItems(withTitles: DownloadAudioFormat.allCases.map(\.title))
        configure(audioFormat, id: "audioFormat", label: "音频格式")
        audioRow = row("音频格式", audioFormat)
        addFullWidth(audioRow)
        configureNote(audioNote, id: "audioNote")
        addFullWidth(audioNote)
        subtitle.addItems(withTitles: ["不下载字幕", "中文（简体）", "中文（繁体）", "English", "自选语言…"])
        configure(subtitle, id: "subtitle", label: "字幕语言")
        addFullWidth(row("字幕语言", subtitle))
        customLanguage.placeholderString = "例如 zh.*,en.*"
        configure(customLanguage, id: "subtitleLanguage", label: "自选字幕语言")
        customLanguage.delegate = self
        customRow = row("语言代码", customLanguage)
        addFullWidth(customRow)
        configure(automatic, id: "automaticSubtitles", label: "也保存自动字幕")
        addFullWidth(automatic)
        configureNote(subtitleNote, id: "subtitleNote")
        addFullWidth(subtitleNote)
        addSeparator()
        configure(clip, id: "clip", label: "只保存指定片段")
        addFullWidth(clip)
        configure(start, id: "start", label: "片段开始时间")
        configure(end, id: "end", label: "片段结束时间")
        start.placeholderString = "00:00"
        end.placeholderString = "01:00"
        start.delegate = self
        end.delegate = self
        for field in [start, end] {
            field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            field.widthAnchor.constraint(equalToConstant: 110).isActive = true
            field.heightAnchor.constraint(equalToConstant: 24).isActive = true
            field.setAccessibilityHelp("输入秒数、分:秒，或者时:分:秒。支持小数秒。")
        }
        let startLabel = label("开始")
        let endLabel = label("结束")
        for view in [startLabel, start, endLabel, end] {
            view.translatesAutoresizingMaskIntoConstraints = false
            timeRow.addSubview(view)
            view.centerYAnchor.constraint(equalTo: timeRow.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            startLabel.leadingAnchor.constraint(equalTo: timeRow.leadingAnchor),
            startLabel.widthAnchor.constraint(equalToConstant: 32),
            start.leadingAnchor.constraint(equalTo: startLabel.trailingAnchor, constant: 8),
            endLabel.leadingAnchor.constraint(equalTo: start.trailingAnchor, constant: 20),
            endLabel.widthAnchor.constraint(equalToConstant: 32),
            end.leadingAnchor.constraint(equalTo: endLabel.trailingAnchor, constant: 8),
            end.trailingAnchor.constraint(lessThanOrEqualTo: timeRow.trailingAnchor)
        ])
        timeRow.heightAnchor.constraint(equalToConstant: 26).isActive = true
        addFullWidth(timeRow)
        configure(accurate, id: "accurate", label: "精准截取，会重新编码")
        addFullWidth(accurate)
        configureNote(clipNote, id: "clipNote")
        addFullWidth(clipNote)

        error.font = .systemFont(ofSize: 12)
        error.textColor = .systemRed
        error.isHidden = true
        error.setAccessibilityIdentifier("downloadOptions.error")
        error.setAccessibilityLabel("下载选项错误")
        let importButton = NSButton(title: "从文件导入…", target: self, action: #selector(importLinks))
        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancel))
        submitButton.target = self
        submitButton.action = #selector(submit)
        submitButton.keyEquivalent = "\r"
        cancelButton.keyEquivalent = "\u{1b}"
        for (button, id) in [(importButton, "import"), (cancelButton, "cancel"), (submitButton, "submit")] {
            button.bezelStyle = .rounded
            button.setAccessibilityIdentifier("downloadOptions." + id)
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        submitButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 94).isActive = true
        let footer = stack([importButton, NSView(), cancelButton, submitButton], vertical: false, spacing: 12)
        configure(remember, id: "remember", label: "记住下载类型、音频和字幕选项")
        remember.toolTip = "仅在成功添加后保存。不会记住链接、播放列表选择或片段范围。取消勾选并成功添加后恢复默认选项。"
        let bottom = stack([remember, error, footer], vertical: true, spacing: 10)
        footer.widthAnchor.constraint(equalTo: bottom.widthAnchor).isActive = true
        error.widthAnchor.constraint(equalTo: bottom.widthAnchor).isActive = true
        bottom.translatesAutoresizingMaskIntoConstraints = false
        base.addSubview(bottom)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: base.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: base.trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: base.topAnchor, constant: 16),
            bottom.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: base.bottomAnchor, constant: -16),
            scroll.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            scroll.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -12),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            form.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            form.topAnchor.constraint(equalTo: document.topAnchor),
            form.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        sheet.initialFirstResponder = editor
        update()
    }

    func show(attachedTo parent: NSWindow, initialText: String,
              onAdd: @escaping ([URL], DownloadMediaOptions, Bool) -> Void) {
        guard !isPresented else { focus(); return }
        callback = onAdd
        kind.selectItem(at: 0)
        audioFormat.selectItem(at: 0)
        subtitle.selectItem(at: 0)
        for button in [automatic, playlist, clip, accurate] { button.state = .off }
        customLanguage.stringValue = ""
        restoreRememberedOptions()
        start.stringValue = "00:00"
        end.stringValue = "01:00"
        closedClipForSubtitles = false
        lastAnalyzedLinks = nil
        editor.string = initialText
        editor.undoManager?.removeAllActions()
        editor.setSelectedRange(NSRange(location: (initialText as NSString).length, length: 0))
        update()
        sheet.setContentSize(NSSize(width: 560, height: 510))
        parent.beginSheet(sheet)
        document.scroll(.zero)
        sheet.makeFirstResponder(editor)
    }

    func dismiss() {
        callback = nil
        if let parent = sheet.sheetParent { parent.endSheet(sheet) }
    }

    private func restoreRememberedOptions() {
        remember.state = .off
        guard let data = defaults.data(forKey: Self.rememberedOptionsKey), data.count <= 4096,
              var options = try? JSONDecoder().decode(DownloadMediaOptions.self, from: data) else { return }
        options.clip = nil
        guard (try? options.validate()) != nil else { return }
        remember.state = .on
        kind.selectItem(at: DownloadMediaKind.allCases.firstIndex(of: options.kind) ?? 0)
        audioFormat.selectItem(at: DownloadAudioFormat.allCases.firstIndex(of: options.audioFormat) ?? 0)
        let languages = ["", "zh-Hans.*,zh-CN.*,zh", "zh-Hant.*,zh-TW.*,zh-HK.*", "en.*"]
        if let index = languages.firstIndex(of: options.subtitleLanguage) { subtitle.selectItem(at: index) }
        else { subtitle.selectItem(at: 4); customLanguage.stringValue = options.subtitleLanguage }
        automatic.state = options.includeAutomaticSubtitles ? .on : .off
    }

    private func saveRememberedOptions(_ options: DownloadMediaOptions) {
        guard remember.state == .on else { defaults.removeObject(forKey: Self.rememberedOptionsKey); return }
        var remembered = options.normalized
        remembered.clip = nil
        if let data = try? JSONEncoder().encode(remembered) { defaults.set(data, forKey: Self.rememberedOptionsKey) }
    }

    private func configure(_ control: NSControl, id: String, label: String) {
        control.target = self
        control.action = #selector(change(_:))
        control.setAccessibilityIdentifier("downloadOptions." + id)
        control.setAccessibilityLabel(label)
        control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }

    private func configureNote(_ field: NSTextField, id: String) {
        field.font = .systemFont(ofSize: 12)
        field.textColor = .secondaryLabelColor
        field.setAccessibilityIdentifier("downloadOptions." + id)
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 13)
        field.setContentHuggingPriority(.required, for: .horizontal)
        return field
    }

    private func note(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 12)
        field.textColor = .secondaryLabelColor
        return field
    }

    private func stack(_ views: [NSView], vertical: Bool, spacing: CGFloat) -> NSStackView {
        let result = NSStackView(views: views)
        result.orientation = vertical ? .vertical : .horizontal
        result.alignment = vertical ? .leading : .centerY
        result.distribution = .fill
        result.spacing = spacing
        return result
    }

    private func row(_ title: String, _ control: NSView) -> NSView {
        let row = NSView()
        let caption = label(title)
        for view in [caption, control] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
            view.centerYAnchor.constraint(equalTo: row.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 28),
            caption.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            caption.widthAnchor.constraint(equalToConstant: 76),
            control.leadingAnchor.constraint(equalTo: caption.trailingAnchor, constant: 12),
            control.widthAnchor.constraint(equalToConstant: 280),
            control.heightAnchor.constraint(equalToConstant: 24),
            control.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor)
        ])
        return row
    }

    private func addFullWidth(_ view: NSView) {
        form.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -8).isActive = true
    }

    private func addSeparator() {
        let line = NSBox()
        line.boxType = .separator
        addFullWidth(line)
    }

    private var selectedKind: DownloadMediaKind {
        let index = kind.indexOfSelectedItem
        return DownloadMediaKind.allCases.indices.contains(index) ? DownloadMediaKind.allCases[index] : .video
    }

    private var selectedAudioFormat: DownloadAudioFormat {
        let index = audioFormat.indexOfSelectedItem
        return DownloadAudioFormat.allCases.indices.contains(index) ? DownloadAudioFormat.allCases[index] : .original
    }

    @objc private func change(_ sender: Any?) {
        if sender as? NSPopUpButton === kind, selectedKind == .subtitles {
            if subtitle.indexOfSelectedItem == 0 { subtitle.selectItem(at: 1) }
            closedClipForSubtitles = clip.state == .on
            clip.state = .off
        }
        update()
    }

    private func update() {
        error.isHidden = true
        // Recommend playlist expansion for each newly entered source, but preserve an explicit
        // checkbox change while the user adjusts the other options for that same source.
        if lastAnalyzedLinks != editor.string {
            lastAnalyzedLinks = editor.string
            let urls = (try? LinkInput.parse(editor.string)) ?? []
            playlist.state = urls.count == 1 && PlaylistLoader.looksLikePlaylist(urls[0]) ? .on : .off
        }
        let audio = selectedKind == .audio
        let subtitlesOnly = selectedKind == .subtitles
        let hasSubtitles = subtitle.indexOfSelectedItem != 0
        audioRow.isHidden = !audio
        audioNote.isHidden = !audio
        if selectedAudioFormat == .original {
            audioNote.stringValue = clip.state == .on && accurate.state == .on
                ? "精准截取会把音轨转换为 AAC/M4A。"
                : "保留网站的原始音轨，不重新压缩；文件格式由来源决定。"
        } else {
            audioNote.stringValue = "转换为 \(selectedAudioFormat.title) 会重新编码音频。"
        }
        customRow.isHidden = subtitle.indexOfSelectedItem != 4
        automatic.isHidden = !hasSubtitles
        automatic.isEnabled = hasSubtitles
        subtitleNote.isHidden = !hasSubtitles && !subtitlesOnly
        subtitleNote.stringValue = subtitlesOnly
            ? (closedClipForSubtitles ? "仅字幕会保存整条内容的 SRT 字幕，片段设置已关闭。" : "仅保存整条内容的 SRT 字幕，不下载视频和音频。")
            : "匹配的字幕会另存为 SRT 文件。未下载到字幕时，仍会保存视频或音频。"
        clip.isEnabled = !subtitlesOnly
        let hasClip = clip.state == .on && !subtitlesOnly
        timeRow.isHidden = !hasClip
        accurate.isHidden = !hasClip
        clipNote.isHidden = !hasClip
        if accurate.state == .on {
            clipNote.stringValue = audio
                ? "按指定时间精准截取。原始音轨和 M4A 选项会编码为 AAC/M4A；MP3 仍为 MP3。可能需要先下载完整文件。"
                : "按指定时间精准截取，视频会编码为 H.264、音频为 AAC。可能需要先下载完整视频。"
        } else {
            clipNote.stringValue = "无损截取保留原始画质和音质，按关键帧截取，实际起止时间可能略有差异。可能需要先下载完整文件。"
        }
        do {
            let analysis = try LinkInput.analyze(editor.string)
            let selectionError = playlistSelectionError(analysis.links, expandPlaylist: playlist.state == .on)
            linkSummary.stringValue = selectionError ?? analysis.summary
            linkSummary.textColor = selectionError == nil ? .secondaryLabelColor : .systemRed
            submitButton.isEnabled = selectionError == nil
            submitButton.title = playlist.state == .on ? "读取播放列表" : "加入 \(analysis.links.count) 个下载"
        } catch {
            linkSummary.stringValue = editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "支持多条链接，也支持直接粘贴完整分享文案。" : error.localizedDescription
            linkSummary.textColor = editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .secondaryLabelColor : .systemRed
            submitButton.isEnabled = false
            submitButton.title = playlist.state == .on ? "读取播放列表" : "加入下载"
        }
        sheet.recalculateKeyViewLoop()
        sheet.contentView?.layoutSubtreeIfNeeded()
    }

    func textDidChange(_ notification: Notification) { update() }
    func controlTextDidChange(_ notification: Notification) { error.isHidden = true }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
           NSApp.currentEvent?.modifierFlags.contains(.command) == true { submit(); return true }
        return false
    }

    private func showError(_ message: String, focus: NSView) {
        // Moving between field editors can synchronously deliver a text-change callback.
        // Finish that transition before presenting the error so it remains visible.
        sheet.makeFirstResponder(focus)
        error.stringValue = message
        error.toolTip = message
        error.isHidden = false
        sheet.contentView?.layoutSubtreeIfNeeded()
        focus.scrollToVisible(focus.bounds)
        NSAccessibility.post(element: error, notification: .valueChanged)
    }

    private func playlistSelectionError(_ urls: [URL], expandPlaylist: Bool) -> String? {
        if expandPlaylist {
            return urls.count == 1 ? nil : "读取播放列表时请只填写一个链接，再选择其中要下载的条目。"
        }
        let hasListOnlyURL = urls.contains { url in
            guard PlaylistLoader.looksLikePlaylist(url) else { return false }
            let hasVideo = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains { $0.name == "v" && $0.value?.isEmpty == false } == true
            return !hasVideo
        }
        return hasListOnlyURL ? "这是播放列表地址，请勾选「读取播放列表并选择条目」，或填写单个视频的链接。" : nil
    }

    @objc private func submit() {
        let urls: [URL]
        do { urls = try LinkInput.parse(editor.string) }
        catch { showError(error.localizedDescription, focus: editor); return }
        let expandPlaylist = playlist.state == .on
        if let message = playlistSelectionError(urls, expandPlaylist: expandPlaylist) {
            showError(message, focus: expandPlaylist ? editor : playlist)
            return
        }
        var options = DownloadMediaOptions()
        options.kind = selectedKind
        options.audioFormat = selectedKind == .audio ? selectedAudioFormat : .original
        switch subtitle.indexOfSelectedItem {
        case 1: options.subtitleLanguage = "zh-Hans.*,zh-CN.*,zh"
        case 2: options.subtitleLanguage = "zh-Hant.*,zh-TW.*,zh-HK.*"
        case 3: options.subtitleLanguage = "en.*"
        case 4: options.subtitleLanguage = customLanguage.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        default: options.subtitleLanguage = ""
        }
        guard subtitle.indexOfSelectedItem != 4 || !options.subtitleLanguage.isEmpty else {
            showError("请输入字幕语言代码，例如 zh.* 或 en.*。", focus: customLanguage); return
        }
        guard selectedKind != .subtitles || !options.subtitleLanguage.isEmpty else {
            showError("仅字幕下载需要先选择字幕语言。", focus: subtitle); return
        }
        options.includeAutomaticSubtitles = !options.subtitleLanguage.isEmpty && automatic.state == .on
        if clip.state == .on && selectedKind != .subtitles {
            let from: Double
            let to: Double
            do { from = try DownloadClip.parseTime(start.stringValue) }
            catch { showError("开始时间无效。请填写秒数、分:秒或时:分:秒。", focus: start); return }
            do { to = try DownloadClip.parseTime(end.stringValue) }
            catch { showError("结束时间无效。请填写秒数、分:秒或时:分:秒。", focus: end); return }
            guard to > from else {
                showError("结束时间必须晚于开始时间。", focus: end); return
            }
            options.clip = DownloadClip(start: from, end: to, accurate: accurate.state == .on)
        }
        do { try options.validate() }
        catch {
            let target: NSView = subtitle.indexOfSelectedItem == 4 ? customLanguage : (clip.state == .on ? end : kind)
            showError(error.localizedDescription, focus: target)
            return
        }
        saveRememberedOptions(options)
        let completion = callback
        dismiss()
        completion?(urls, options, expandPlaylist)
    }

    @objc private func pasteLinks() {
        let value = clipboardText()
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showError("剪贴板里没有文字链接。请先复制视频的分享链接。", focus: editor); return
        }
        let prefix = editor.string.isEmpty || editor.string.last?.isWhitespace == true ? "" : "\n"
        editor.insertText(prefix + value, replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
        update()
        sheet.makeFirstResponder(editor)
    }

    @objc private func cancel() { dismiss() }

    @objc private func importLinks() {
        let panel = NSOpenPanel()
        panel.title = "导入链接文件"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.plainText, .text]
        panel.beginSheetModal(for: sheet) { [weak self] response in
            guard let self, response == .OK, let file = panel.url else { return }
            do {
                let resource = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard resource.isRegularFile == true, (resource.fileSize ?? 0) <= 1_048_576 else {
                    self.showError("请选择不超过 1 MB 的链接文本文件。", focus: self.editor)
                    return
                }
                var encoding = String.Encoding.utf8
                let content = try String(contentsOf: file, usedEncoding: &encoding)
                let current = self.editor.string
                let prefix = current.isEmpty || current.last?.isWhitespace == true ? "" : "\n"
                self.editor.insertText(prefix + content, replacementRange: NSRange(location: (current as NSString).length, length: 0))
                self.update()
                self.sheet.makeFirstResponder(self.editor)
            } catch { self.showError("无法读取这个文本文件。请选择包含链接的文本文件。", focus: self.editor) }
        }
    }
}
