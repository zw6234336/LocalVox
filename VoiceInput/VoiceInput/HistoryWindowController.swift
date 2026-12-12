import Cocoa

final class HistoryWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {

    private var tableView: NSTableView!
    private var scrollView: NSScrollView!
    private var clearButton: NSButton!
    private var copyButton: NSButton!
    private var copyRawButton: NSButton!
    private var diffButton: NSButton!
    private var restoreRawButton: NSButton!
    private var deleteButton: NSButton!
    private var recordCountLabel: NSTextField!
    private var emptyImageView: NSImageView!
    private var emptyLabel: NSTextField!
    private var emptyDetailLabel: NSTextField!
    private var copyFeedbackWorkItem: DispatchWorkItem?
    private var activeCopyFeedbackReset: (() -> Void)?

    private var records: [TranscriptionRecord] = []
    var onRestoreRaw: ((TranscriptionRecord) -> Void)?
    var onRequestCloudLearning: ((TranscriptionRecord) -> Void)?
    private let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm:ss"
        return df
    }()

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "转写历史"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unifiedCompact
        window.backgroundColor = .windowBackgroundColor
        window.center()
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 360)
        window.isMovableByWindowBackground = true

        self.init(window: window)
        setupUI()
        loadHistory()

        // Listen for history updates
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(historyUpdated),
            name: .transcriptionHistoryUpdated,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupUI() {
        guard let contentView = window?.contentView else { return }

        let padding: CGFloat = 20
        let width: CGFloat = 760

        let headerBackground = NSVisualEffectView(frame: NSRect(x: 0, y: 452, width: width, height: 88))
        headerBackground.material = .headerView
        headerBackground.blendingMode = .withinWindow
        headerBackground.state = .followsWindowActiveState
        headerBackground.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(headerBackground)

        let titleLabel = NSTextField(labelWithString: "最近转写")
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.frame = NSRect(x: padding, y: 500, width: 240, height: 26)
        titleLabel.autoresizingMask = [.maxXMargin, .minYMargin]
        contentView.addSubview(titleLabel)

        recordCountLabel = NSTextField(labelWithString: "")
        recordCountLabel.font = .systemFont(ofSize: 12)
        recordCountLabel.textColor = .secondaryLabelColor
        recordCountLabel.frame = NSRect(x: padding, y: 480, width: 300, height: 17)
        recordCountLabel.autoresizingMask = [.maxXMargin, .minYMargin]
        contentView.addSubview(recordCountLabel)

        // Keep the frequent action nearest to the pointer and make destructive actions visually distinct.
        copyButton = makeToolbarButton(title: "复制成稿", symbolName: "doc.on.doc", action: #selector(copySelected))
        copyButton.frame = NSRect(x: width - padding - 68, y: 494, width: 68, height: 28)
        contentView.addSubview(copyButton)

        copyRawButton = makeToolbarButton(title: "复制原文", symbolName: "text.badge.minus", action: #selector(copyRawSelected))
        copyRawButton.frame = NSRect(x: width - padding - 68 - 78, y: 494, width: 74, height: 28)
        contentView.addSubview(copyRawButton)

        diffButton = makeToolbarButton(title: "对比", symbolName: "arrow.left.arrow.right", action: #selector(showSelectedDiff))
        diffButton.frame = NSRect(x: width - padding - 68 - 78 - 58, y: 494, width: 54, height: 28)
        diffButton.toolTip = "查看原文与成稿的差异"
        contentView.addSubview(diffButton)

        restoreRawButton = makeToolbarButton(title: "回写原文", symbolName: "arrow.uturn.backward", action: #selector(restoreRawSelected))
        restoreRawButton.frame = NSRect(x: width - padding - 68 - 78 - 58 - 78, y: 494, width: 74, height: 28)
        restoreRawButton.toolTip = "将原始识别文本安全写入当前聚焦的输入框"
        contentView.addSubview(restoreRawButton)

        deleteButton = makeToolbarButton(title: "删除", symbolName: "trash", action: #selector(deleteSelected))
        deleteButton.frame = NSRect(x: width - padding - 68 - 78 - 58 - 78 - 68, y: 494, width: 64, height: 28)
        deleteButton.contentTintColor = .systemRed
        contentView.addSubview(deleteButton)

        clearButton = makeToolbarButton(title: "清空", symbolName: "trash.slash", action: #selector(clearHistory))
        clearButton.frame = NSRect(x: width - padding - 68 - 78 - 58 - 78 - 68 - 68, y: 494, width: 62, height: 28)
        clearButton.toolTip = "清空全部转写记录"
        clearButton.contentTintColor = .systemRed
        contentView.addSubview(clearButton)

        // Table view
        scrollView = NSScrollView(frame: NSRect(x: padding, y: padding, width: width - padding * 2, height: 416))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .lineBorder
        scrollView.autohidesScrollers = true
        scrollView.autoresizingMask = [.width, .height]

        tableView = NSTableView()
        tableView.delegate = self
        tableView.dataSource = self
        tableView.rowHeight = 52
        tableView.allowsMultipleSelection = false
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        let timeColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("time"))
        timeColumn.title = "时间"
        timeColumn.width = 100
        timeColumn.minWidth = 80
        timeColumn.isEditable = false
        tableView.addTableColumn(timeColumn)

        let statusColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("status"))
        statusColumn.title = "状态"
        statusColumn.width = 92
        statusColumn.minWidth = 76
        statusColumn.isEditable = false
        tableView.addTableColumn(statusColumn)

        let rawColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("raw"))
        rawColumn.title = "原始识别"
        rawColumn.width = 250
        rawColumn.minWidth = 100
        rawColumn.isEditable = false
        tableView.addTableColumn(rawColumn)

        let finalColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("final"))
        finalColumn.title = "最终输出"
        finalColumn.width = 260
        finalColumn.minWidth = 100
        finalColumn.isEditable = false
        tableView.addTableColumn(finalColumn)

        scrollView.documentView = tableView
        contentView.addSubview(scrollView)

        // Empty state keeps a first-time user oriented instead of leaving a blank table.
        emptyImageView = NSImageView(frame: NSRect(x: width / 2 - 20, y: 272, width: 40, height: 40))
        emptyImageView.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
        emptyImageView.contentTintColor = .tertiaryLabelColor
        emptyImageView.imageScaling = .scaleProportionallyUpOrDown
        emptyImageView.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        emptyImageView.isHidden = true
        contentView.addSubview(emptyImageView)

        emptyLabel = NSTextField(labelWithString: "还没有转写记录")
        emptyLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        emptyLabel.textColor = .labelColor
        emptyLabel.alignment = .center
        emptyLabel.frame = NSRect(x: 0, y: 242, width: width, height: 20)
        emptyLabel.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        emptyLabel.isHidden = true
        contentView.addSubview(emptyLabel)

        emptyDetailLabel = NSTextField(labelWithString: "完成一次语音输入后，记录会显示在这里。")
        emptyDetailLabel.font = NSFont.systemFont(ofSize: 12)
        emptyDetailLabel.textColor = .secondaryLabelColor
        emptyDetailLabel.alignment = .center
        emptyDetailLabel.frame = NSRect(x: 0, y: 222, width: width, height: 18)
        emptyDetailLabel.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        emptyDetailLabel.isHidden = true
        contentView.addSubview(emptyDetailLabel)

        // Auto-resize toolbar buttons
        clearButton.autoresizingMask = [.minXMargin, .minYMargin]
        copyButton.autoresizingMask = [.minXMargin, .minYMargin]
        copyRawButton.autoresizingMask = [.minXMargin, .minYMargin]
        diffButton.autoresizingMask = [.minXMargin, .minYMargin]
        restoreRawButton.autoresizingMask = [.minXMargin, .minYMargin]
        deleteButton.autoresizingMask = [.minXMargin, .minYMargin]
    }

    private func loadHistory() {
        records = TranscriptionHistory.shared.records
        tableView.reloadData()
        updateEmptyState()
    }

    private func updateEmptyState() {
        let isEmpty = records.isEmpty
        emptyImageView.isHidden = !isEmpty
        emptyLabel.isHidden = !isEmpty
        emptyDetailLabel.isHidden = !isEmpty
        scrollView.isHidden = records.isEmpty
        clearButton.isEnabled = !records.isEmpty
        let hasSelection = tableView.selectedRow >= 0 && tableView.selectedRow < records.count
        copyButton.isEnabled = hasSelection
        copyRawButton.isEnabled = hasSelection
        diffButton.isEnabled = hasSelection
        restoreRawButton.isEnabled = hasSelection && !(selectedRecord?.rawText.isEmpty ?? true)
        deleteButton.isEnabled = hasSelection
        recordCountLabel.stringValue = isEmpty ? "完成语音输入后，原文、成稿和恢复状态会保存在本机" : "共 \(records.count) 条会话记录 · 保存在本机"
    }

    @objc private func historyUpdated() {
        loadHistory()
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "确认清空历史"
        alert.informativeText = "确定要清空所有转写历史记录吗？此操作不可撤销。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")

        if alert.runModal() == .alertFirstButtonReturn {
            TranscriptionHistory.shared.clear()
            loadHistory()
        }
    }

    @objc private func copySelected() {
        guard let record = selectedRecord else {
            NSSound.beep()
            return
        }
        copy(record.finalText)
        showCopyConfirmation()
    }

    @objc private func copyRawSelected() {
        guard let record = selectedRecord else {
            NSSound.beep()
            return
        }
        copy(record.rawText)
        showCopyConfirmation(
            button: copyRawButton,
            originalTitle: "复制原文",
            originalSymbolName: "text.badge.minus"
        )
    }

    @objc private func restoreRawSelected() {
        guard let record = selectedRecord, !record.rawText.isEmpty else {
            NSSound.beep()
            return
        }
        onRestoreRaw?(record)
    }

    @objc private func showSelectedDiff() {
        guard let record = selectedRecord else {
            NSSound.beep()
            return
        }

        let diffText = makeReadableDiff(before: record.rawText, after: record.finalText)
        let target = record.targetApplication.map { "\n目标应用：\($0)" } ?? ""
        let note = record.processingNote.map { "\n处理说明：\($0)" } ?? ""
        let failure = record.failureDescription.map { "\n状态说明：\($0)" } ?? ""
        let cloudValidation: String
        if let status = record.cloudValidationStatus {
            let cloudText = record.cloudValidatedText.map { "\n云端校验文本：\n\($0)" } ?? ""
            cloudValidation = "\n云端校验：\(status.displayName)\(cloudText)"
        } else {
            cloudValidation = ""
        }
        let timings: String
        if record.stageDurations.isEmpty {
            timings = ""
        } else {
            let summary = record.stageDurations
                .sorted(by: { $0.key < $1.key })
                .map { "\($0.key) \($0.value)ms" }
                .joined(separator: " · ")
            timings = "\n处理耗时：\(summary)"
        }

        let alert = NSAlert()
        alert.messageText = "原文与成稿对比 · \(record.deliveryStatus.displayName)"
        alert.informativeText = "原始识别：\n\(record.rawText.isEmpty ? "（等待恢复）" : record.rawText)\n\n成稿输出：\n\(record.finalText.isEmpty ? "（等待恢复）" : record.finalText)\n\n差异：\n\(diffText)\n\n档位：\(record.cleanupLevel.displayName) · \(record.scenario.displayName)\(target)\(note)\(failure)\(cloudValidation)\(timings)"
        alert.addButton(withTitle: "纠正并学习")
        alert.addButton(withTitle: "复制成稿")
        alert.addButton(withTitle: "复制原文")
        let canCopyCloudValidation = !(record.cloudValidatedText?.isEmpty ?? true)
        let canRequestCloudLearning = record.cloudValidationStatus == .differs && canCopyCloudValidation
        var copyCloudButtonIndex: Int?
        if canCopyCloudValidation {
            alert.addButton(withTitle: "复制云端校验")
            copyCloudButtonIndex = 3
        }
        var cloudLearningButtonIndex: Int?
        if canRequestCloudLearning {
            alert.addButton(withTitle: "云端学习建议")
            cloudLearningButtonIndex = 4
        }
        alert.addButton(withTitle: "关闭")
        let response = alert.runModal()
        let responseIndex = Int(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
        if responseIndex == 0 {
            showManualCorrectionDialog(for: record)
        } else if responseIndex == 1 {
            copy(record.finalText)
        } else if responseIndex == 2 {
            copy(record.rawText)
        } else if let copyCloudButtonIndex, responseIndex == copyCloudButtonIndex {
            copy(record.cloudValidatedText ?? "")
        } else if let cloudLearningButtonIndex, responseIndex == cloudLearningButtonIndex {
            onRequestCloudLearning?(record)
        }
    }

    private func showManualCorrectionDialog(for record: TranscriptionRecord) {
        let alert = NSAlert()
        alert.messageText = "纠正并学习"
        alert.informativeText = "填写本次识别错的关键词和正确词。确认后会立即用于后续本地识别热词、云端识别提示词和文本纠正；不会上传本条历史。"
        alert.addButton(withTitle: "加入个人词典")
        alert.addButton(withTitle: "取消")

        let sourceField = NSTextField(string: "")
        sourceField.placeholderString = "例如：配森"
        let replacementField = NSTextField(string: "")
        replacementField.placeholderString = "例如：Python"
        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 7
        form.addArrangedSubview(makeCorrectionField(label: "识别错词", field: sourceField))
        form.addArrangedSubview(makeCorrectionField(label: "正确词", field: replacementField))
        alert.accessoryView = form

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let source = ReplacementRulePolicy.normalizedTerm(sourceField.stringValue)
        let replacement = ReplacementRulePolicy.normalizedTerm(replacementField.stringValue)
        if let validationMessage = ReplacementRulePolicy.validationMessage(original: source, replacement: replacement) {
            presentLearningError(validationMessage)
            return
        }
        guard ReplacementDictionary.shared.upsertConfirmedRule(original: source, replacement: replacement) != nil else {
            presentLearningError("词条未能保存，请稍后重试。")
            return
        }

        var updatedRecord = record
        let note = "已确认学习词条“\(source)”→“\(replacement)”，将用于后续识别。"
        updatedRecord.processingNote = [record.processingNote, note]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        TranscriptionHistory.shared.update(updatedRecord)

        let confirmation = NSAlert()
        confirmation.messageText = "已加入个人词典"
        confirmation.informativeText = "“\(source)”会在后处理时替换为“\(replacement)”，正确词也已作为后续本地和云端识别提示词。"
        confirmation.addButton(withTitle: "好")
        confirmation.runModal()
    }

    private func makeCorrectionField(label: String, field: NSTextField) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        let title = NSTextField(labelWithString: label)
        title.setContentHuggingPriority(.required, for: .horizontal)
        title.widthAnchor.constraint(equalToConstant: 64).isActive = true
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        row.addArrangedSubview(title)
        row.addArrangedSubview(field)
        return row
    }

    private func presentLearningError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "无法加入个人词典"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc private func deleteSelected() {
        let row = tableView.selectedRow
        guard row >= 0 && row < records.count else {
            NSSound.beep()
            return
        }

        TranscriptionHistory.shared.remove(id: records[row].id)
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        return records.count
    }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row < records.count else { return nil }
        let record = records[row]

        switch tableColumn?.identifier.rawValue {
        case "time":
            return dateFormatter.string(from: record.timestamp)
        case "status":
            return record.deliveryStatus.displayName
        case "raw":
            return record.rawText
        case "final":
            return record.finalText
        default:
            return nil
        }
    }

    // MARK: - NSTableViewDelegate

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateEmptyState()
    }

    func tableView(_ tableView: NSTableView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn: NSTableColumn?, row: Int, mouseLocation: NSPoint) -> String {
        guard row < records.count else { return "" }
        let record = records[row]

        switch tableColumn?.identifier.rawValue {
        case "status":
            return record.failureDescription ?? record.processingNote ?? record.deliveryStatus.displayName
        case "raw":
            return record.rawText
        case "final":
            return record.finalText
        default:
            return ""
        }
    }

    private func makeToolbarButton(title: String, symbolName: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)
        button.imagePosition = .imageLeading
        button.toolTip = title
        button.setAccessibilityLabel(title)
        return button
    }

    private var selectedRecord: TranscriptionRecord? {
        let row = tableView.selectedRow
        guard row >= 0 && row < records.count else { return nil }
        return records[row]
    }

    private func makeReadableDiff(before: String, after: String) -> String {
        let segments = TextDiff.make(before: before, after: after)
        guard !segments.isEmpty else { return "原文与成稿一致" }
        return segments.map { segment in
            switch segment.kind {
            case .unchanged: return segment.text
            case .removed: return "[-\(segment.text)-]"
            case .added: return "{+\(segment.text)+}"
            }
        }.joined()
    }

    private func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func showCopyConfirmation(
        button: NSButton? = nil,
        originalTitle: String = "复制成稿",
        originalSymbolName: String = "doc.on.doc"
    ) {
        guard let targetButton = button ?? copyButton else { return }
        copyFeedbackWorkItem?.cancel()
        activeCopyFeedbackReset?()

        targetButton.title = "已复制"
        targetButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已复制")
        targetButton.contentTintColor = .systemGreen

        let restore: () -> Void = { [weak targetButton] in
            targetButton?.title = originalTitle
            targetButton?.image = NSImage(systemSymbolName: originalSymbolName, accessibilityDescription: originalTitle)
            targetButton?.contentTintColor = nil
        }
        activeCopyFeedbackReset = restore

        let resetWorkItem = DispatchWorkItem { [weak self] in
            restore()
            self?.activeCopyFeedbackReset = nil
            self?.copyFeedbackWorkItem = nil
        }
        copyFeedbackWorkItem = resetWorkItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: resetWorkItem)
    }
}
