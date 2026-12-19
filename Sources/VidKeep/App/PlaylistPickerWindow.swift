import AppKit

private final class PlaylistTable: NSTableView {
    var onToggleSelection: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            onToggleSelection?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Selects entries only; the app's ordinary queue remains responsible for each download.
final class PlaylistPickerWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 660, height: 530),
                                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    private let heading = NSTextField(labelWithString: "播放列表")
    private let explanation = NSTextField(wrappingLabelWithString: "")
    private let table = PlaylistTable()
    private let count = NSTextField(labelWithString: "")
    private let add = NSButton(title: "加入下载队列", target: nil, action: nil)
    private var entries: [PlaylistEntry] = []
    private var selected = Set<UUID>()
    private var onSelect: (([URL]) -> Void)?

    override init() {
        super.init()
        panel.title = "选择播放列表中的视频"
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 500, height: 380)
        guard let content = panel.contentView else { return }
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        heading.setAccessibilityIdentifier("playlist.title")
        explanation.font = .systemFont(ofSize: 12)
        explanation.textColor = .secondaryLabelColor
        explanation.setAccessibilityIdentifier("playlist.note")
        explanation.setContentHuggingPriority(.required, for: .vertical)
        let all = NSButton(title: "全选", target: self, action: #selector(selectAll))
        let none = NSButton(title: "全不选", target: self, action: #selector(selectNone))
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelSelection))
        for button in [all, none, cancel, add] { button.bezelStyle = .rounded }
        all.setAccessibilityIdentifier("playlist.selectAll")
        none.setAccessibilityIdentifier("playlist.selectNone")
        cancel.setAccessibilityIdentifier("playlist.cancel")
        add.setAccessibilityIdentifier("playlist.add")
        cancel.keyEquivalent = "\u{1b}"
        add.keyEquivalent = "\r"
        add.target = self; add.action = #selector(submit)
        count.font = .systemFont(ofSize: 12)
        count.textColor = .secondaryLabelColor
        count.setAccessibilityIdentifier("playlist.count")

        table.delegate = self; table.dataSource = self
        table.rowHeight = 32
        table.intercellSpacing = NSSize(width: 8, height: 2)
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("播放列表视频")
        table.setAccessibilityIdentifier("playlist.entries")
        table.setAccessibilityHelp("勾选要下载的视频。可用上下方向键选行，再按空格切换是否下载。")
        let selection = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("selected"))
        selection.title = "选择"; selection.width = 82; selection.minWidth = 74; selection.maxWidth = 100
        let title = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        title.title = "视频"; title.width = 500; title.minWidth = 260
        table.addTableColumn(selection); table.addTableColumn(title)
        table.onToggleSelection = { [weak self] in
            guard let self, self.entries.indices.contains(self.table.selectedRow) else { return }
            self.toggle(self.table.selectedRow)
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        for view in [heading, explanation, all, none, scroll, count, cancel, add] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            heading.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            heading.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            explanation.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            explanation.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            explanation.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            all.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            all.topAnchor.constraint(equalTo: explanation.bottomAnchor, constant: 12),
            none.leadingAnchor.constraint(equalTo: all.trailingAnchor, constant: 8),
            none.centerYAnchor.constraint(equalTo: all.centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: all.bottomAnchor, constant: 10),
            scroll.bottomAnchor.constraint(equalTo: add.topAnchor, constant: -16),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            add.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            add.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            add.widthAnchor.constraint(greaterThanOrEqualToConstant: 138),
            cancel.trailingAnchor.constraint(equalTo: add.leadingAnchor, constant: -10),
            cancel.centerYAnchor.constraint(equalTo: add.centerYAnchor),
            count.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            count.centerYAnchor.constraint(equalTo: add.centerYAnchor),
            count.trailingAnchor.constraint(lessThanOrEqualTo: cancel.leadingAnchor, constant: -12)
        ])
        panel.initialFirstResponder = table
    }

    func show(attachedTo parent: NSWindow, playlist: PlaylistResult, onSelect: @escaping ([URL]) -> Void) {
        guard panel.sheetParent == nil else { panel.makeKey(); return }
        entries = playlist.entries
        selected = Set(entries.map(\.id))
        self.onSelect = onSelect
        heading.stringValue = playlist.title
        heading.toolTip = playlist.title
        var notes = ["勾选要下载的视频，每项会作为独立任务加入队列。"]
        if playlist.truncated {
            notes.append("本次只读取列表前 \(PlaylistLoader.entryLimit) 项；其余视频请单独添加链接。")
        }
        if playlist.skippedCount > 0 { notes.append("已略过 \(playlist.skippedCount) 项重复或无法识别的链接。") }
        explanation.stringValue = notes.joined(separator: "\n")
        table.reloadData()
        table.deselectAll(nil)
        refreshCount()
        parent.beginSheet(panel)
        panel.makeFirstResponder(table)
    }

    func dismiss() {
        onSelect = nil
        if let parent = panel.sheetParent { parent.endSheet(panel) }
        panel.orderOut(nil)
        entries.removeAll(); selected.removeAll()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        if tableColumn?.identifier.rawValue == "selected" {
            let checkbox = NSButton(checkboxWithTitle: String(entry.index), target: self, action: #selector(toggleEntry(_:)))
            checkbox.tag = row
            checkbox.state = selected.contains(entry.id) ? .on : .off
            checkbox.setAccessibilityLabel("选择第 \(entry.index) 项：\(entry.title)")
            checkbox.setAccessibilityIdentifier("playlist.entry.\(entry.id.uuidString)")
            return checkbox
        }
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: entry.title)
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: 13)
        label.toolTip = entry.title
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label); cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    private func toggle(_ row: Int) {
        guard entries.indices.contains(row) else { return }
        let id = entries[row].id
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        refreshCount()
    }

    private func refreshCount() {
        count.stringValue = "已选 \(selected.count) / \(entries.count) 项"
        add.title = "加入 \(selected.count) 个任务"
        add.isEnabled = !selected.isEmpty
    }

    @objc private func toggleEntry(_ sender: NSButton) { toggle(sender.tag) }
    @objc private func selectAll() { selected = Set(entries.map(\.id)); table.reloadData(); refreshCount() }
    @objc private func selectNone() { selected.removeAll(); table.reloadData(); refreshCount() }
    @objc private func cancelSelection() { dismiss() }
    @objc private func submit() {
        let chosen = entries.filter { selected.contains($0.id) }.map(\.url)
        guard !chosen.isEmpty else { return }
        let callback = onSelect
        dismiss()
        callback?(chosen)
    }
}
