import Cocoa

final class LearningWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: CorrectionLearningStore
    private var suggestions: [CorrectionSuggestion] = []
    private var tableView: NSTableView!
    private var countLabel: NSTextField!
    private var acceptButton: NSButton!
    private var dismissButton: NSButton!
    private var clearButton: NSButton!

    convenience init(store: CorrectionLearningStore = .shared) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "个人学习建议"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unifiedCompact
        window.minSize = NSSize(width: 500, height: 320)
        window.isReleasedWhenClosed = false
        self.init(window: window, store: store)
        setupUI()
        reload()
    }

    private init(window: NSWindow, store: CorrectionLearningStore) {
        self.store = store
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let contentView = window?.contentView else { return }
        let padding: CGFloat = 20
        let width: CGFloat = 640

        let title = NSTextField(labelWithString: "本地修正建议")
        title.font = .systemFont(ofSize: 20, weight: .bold)
        title.frame = NSRect(x: padding, y: 370, width: 240, height: 26)
        title.autoresizingMask = [.maxXMargin, .minYMargin]
        contentView.addSubview(title)

        countLabel = NSTextField(labelWithString: "")
        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        countLabel.frame = NSRect(x: padding, y: 350, width: 360, height: 17)
        countLabel.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(countLabel)

        acceptButton = makeButton(title: "加入词典", symbol: "checkmark", action: #selector(acceptSelected))
        acceptButton.frame = NSRect(x: width - padding - 82, y: 368, width: 78, height: 28)
        contentView.addSubview(acceptButton)
        dismissButton = makeButton(title: "忽略", symbol: "xmark", action: #selector(dismissSelected))
        dismissButton.frame = NSRect(x: width - padding - 82 - 62, y: 368, width: 58, height: 28)
        contentView.addSubview(dismissButton)
        clearButton = makeButton(title: "清空", symbol: "trash.slash", action: #selector(clearSuggestions))
        clearButton.frame = NSRect(x: width - padding - 82 - 62 - 62, y: 368, width: 58, height: 28)
        clearButton.contentTintColor = .systemRed
        contentView.addSubview(clearButton)

        let hint = NSTextField(labelWithString: "本地成稿或你主动请求的云端建议都会在此等待确认；接受后才会写入个人词典。")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: padding, y: 326, width: width - padding * 2, height: 16)
        hint.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(hint)

        let scroll = NSScrollView(frame: NSRect(x: padding, y: padding, width: width - padding * 2, height: 292))
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        scroll.autoresizingMask = [.width, .height]
        tableView = NSTableView()
        tableView.delegate = self
        tableView.dataSource = self
        tableView.rowHeight = 36
        tableView.allowsMultipleSelection = false
        tableView.usesAlternatingRowBackgroundColors = true
        addColumn(id: "source", title: "识别结果", width: 180, minWidth: 120)
        addColumn(id: "replacement", title: "建议替换为", width: 190, minWidth: 130)
        addColumn(id: "origin", title: "来源", width: 100, minWidth: 82)
        addColumn(id: "count", title: "出现", width: 70, minWidth: 56)
        scroll.documentView = tableView
        contentView.addSubview(scroll)

        for button in [acceptButton, dismissButton, clearButton] {
            button?.autoresizingMask = [.minXMargin, .minYMargin]
        }
    }

    private func addColumn(id: String, title: String, width: CGFloat, minWidth: CGFloat) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        column.minWidth = minWidth
        tableView.addTableColumn(column)
    }

    func reload() {
        suggestions = store.suggestions
        tableView?.reloadData()
        countLabel?.stringValue = suggestions.isEmpty ? "暂无建议。可在菜单中开启“生成本地修正建议”。" : "共 \(suggestions.count) 条待确认建议"
        clearButton?.isEnabled = !suggestions.isEmpty
        updateSelectionState()
    }

    private func updateSelectionState() {
        let enabled = selectedSuggestion != nil
        acceptButton?.isEnabled = enabled
        dismissButton?.isEnabled = enabled
    }

    @objc private func acceptSelected() {
        guard let suggestion = selectedSuggestion else { return }
        let normalizedSource = ReplacementRulePolicy.normalizedTerm(suggestion.source)
        if let existing = ReplacementDictionary.shared.entries.first(where: {
            ReplacementRulePolicy.normalizedTerm($0.original) == normalizedSource
        }) {
            guard existing.replacement != suggestion.replacement else {
                _ = store.accept(id: suggestion.id)
                reload()
                return
            }

            let alert = NSAlert()
            alert.messageText = "词典已有同名词条"
            alert.informativeText = "“\(suggestion.source)”当前替换为“\(existing.replacement)”。是否改为本次建议“\(suggestion.replacement)”？"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "替换现有词条")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            var updated = existing
            updated.replacement = suggestion.replacement
            ReplacementDictionary.shared.update(updated)
        } else {
            ReplacementDictionary.shared.add(original: suggestion.source, replacement: suggestion.replacement)
        }
        _ = store.accept(id: suggestion.id)
        reload()
    }

    @objc private func dismissSelected() {
        guard let suggestion = selectedSuggestion else { return }
        store.dismiss(id: suggestion.id)
        reload()
    }

    @objc private func clearSuggestions() {
        guard !suggestions.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "清空所有建议？"
        alert.informativeText = "这不会删除已经加入个人词典的词条。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.clear()
        reload()
    }

    private var selectedSuggestion: CorrectionSuggestion? {
        let row = tableView.selectedRow
        guard row >= 0 && row < suggestions.count else { return nil }
        return suggestions[row]
    }

    private func makeButton(title: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageLeading
        return button
    }

    func numberOfRows(in tableView: NSTableView) -> Int { suggestions.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row < suggestions.count else { return nil }
        let suggestion = suggestions[row]
        switch tableColumn?.identifier.rawValue {
        case "source": return suggestion.source
        case "replacement": return suggestion.replacement
        case "origin": return suggestion.origin.displayName
        case "count": return "\(suggestion.occurrences) 次"
        default: return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateSelectionState()
    }
}
