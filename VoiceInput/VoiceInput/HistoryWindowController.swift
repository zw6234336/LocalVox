import Cocoa

final class HistoryWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {

    private var tableView: NSTableView!
    private var scrollView: NSScrollView!
    private var titleLabel: NSTextField!
    private var timeColumn: NSTableColumn!
    private var statusColumn: NSTableColumn!
    private var rawColumn: NSTableColumn!
    private var finalColumn: NSTableColumn!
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
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 540),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("history.window.title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unifiedCompact
        window.backgroundColor = .windowBackgroundColor
        window.center()
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 820, height: 360)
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
        let width: CGFloat = 840

        let headerBackground = NSVisualEffectView(frame: NSRect(x: 0, y: 452, width: width, height: 88))
        headerBackground.material = .headerView
        headerBackground.blendingMode = .withinWindow
        headerBackground.state = .followsWindowActiveState
        headerBackground.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(headerBackground)

        titleLabel = NSTextField(labelWithString: L10n.tr("history.header.title"))
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.frame = NSRect(x: padding, y: 500, width: 290, height: 26)
        titleLabel.autoresizingMask = [.maxXMargin, .minYMargin]
        contentView.addSubview(titleLabel)

        recordCountLabel = NSTextField(labelWithString: "")
        recordCountLabel.font = .systemFont(ofSize: 12)
        recordCountLabel.textColor = .secondaryLabelColor
        recordCountLabel.frame = NSRect(x: padding, y: 480, width: 320, height: 17)
        recordCountLabel.autoresizingMask = [.maxXMargin, .minYMargin]
        contentView.addSubview(recordCountLabel)

        // Keep the frequent action nearest to the pointer and make destructive actions visually distinct.
        copyButton = makeToolbarButton(title: L10n.tr("common.copy_final"), symbolName: "doc.on.doc", action: #selector(copySelected))
        copyButton.frame = NSRect(x: width - padding - 96, y: 494, width: 96, height: 28)
        contentView.addSubview(copyButton)

        copyRawButton = makeToolbarButton(title: L10n.tr("common.copy_raw"), symbolName: "text.badge.minus", action: #selector(copyRawSelected))
        copyRawButton.frame = NSRect(x: width - padding - 96 - 88, y: 494, width: 84, height: 28)
        contentView.addSubview(copyRawButton)

        diffButton = makeToolbarButton(title: L10n.tr("history.toolbar.diff"), symbolName: "arrow.left.arrow.right", action: #selector(showSelectedDiff))
        diffButton.frame = NSRect(x: width - padding - 96 - 88 - 62, y: 494, width: 58, height: 28)
        diffButton.toolTip = L10n.tr("history.toolbar.diff.tooltip")
        contentView.addSubview(diffButton)

        restoreRawButton = makeToolbarButton(title: L10n.tr("history.toolbar.restore_raw"), symbolName: "arrow.uturn.backward", action: #selector(restoreRawSelected))
        restoreRawButton.frame = NSRect(x: width - padding - 96 - 88 - 62 - 92, y: 494, width: 88, height: 28)
        restoreRawButton.toolTip = L10n.tr("history.toolbar.restore_raw.tooltip")
        contentView.addSubview(restoreRawButton)

        deleteButton = makeToolbarButton(title: L10n.tr("common.delete"), symbolName: "trash", action: #selector(deleteSelected))
        deleteButton.frame = NSRect(x: width - padding - 96 - 88 - 62 - 92 - 72, y: 494, width: 68, height: 28)
        deleteButton.contentTintColor = .systemRed
        contentView.addSubview(deleteButton)

        clearButton = makeToolbarButton(title: L10n.tr("common.clear"), symbolName: "trash.slash", action: #selector(clearHistory))
        clearButton.frame = NSRect(x: width - padding - 96 - 88 - 62 - 92 - 72 - 68, y: 494, width: 64, height: 28)
        clearButton.toolTip = L10n.tr("history.toolbar.clear.tooltip")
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

        timeColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("time"))
        timeColumn.title = L10n.tr("history.col.time")
        timeColumn.width = 100
        timeColumn.minWidth = 80
        timeColumn.isEditable = false
        tableView.addTableColumn(timeColumn)

        statusColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("status"))
        statusColumn.title = L10n.tr("history.col.status")
        statusColumn.width = 100
        statusColumn.minWidth = 82
        statusColumn.isEditable = false
        tableView.addTableColumn(statusColumn)

        rawColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("raw"))
        rawColumn.title = L10n.tr("history.col.raw")
        rawColumn.width = 285
        rawColumn.minWidth = 100
        rawColumn.isEditable = false
        tableView.addTableColumn(rawColumn)

        finalColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("final"))
        finalColumn.title = L10n.tr("history.col.final")
        finalColumn.width = 295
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

        emptyLabel = NSTextField(labelWithString: L10n.tr("history.empty.title"))
        emptyLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        emptyLabel.textColor = .labelColor
        emptyLabel.alignment = .center
        emptyLabel.frame = NSRect(x: 0, y: 242, width: width, height: 20)
        emptyLabel.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        emptyLabel.isHidden = true
        contentView.addSubview(emptyLabel)

        emptyDetailLabel = NSTextField(labelWithString: L10n.tr("history.empty.detail"))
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
        recordCountLabel.stringValue = isEmpty ? L10n.tr("history.count.empty") : L10n.fmt("history.count.nonempty", records.count)
    }

    func reloadLocalizedUI() {
        window?.title = L10n.tr("history.window.title")
        titleLabel?.stringValue = L10n.tr("history.header.title")
        copyButton?.title = L10n.tr("common.copy_final")
        copyRawButton?.title = L10n.tr("common.copy_raw")
        diffButton?.title = L10n.tr("history.toolbar.diff")
        diffButton?.toolTip = L10n.tr("history.toolbar.diff.tooltip")
        restoreRawButton?.title = L10n.tr("history.toolbar.restore_raw")
        restoreRawButton?.toolTip = L10n.tr("history.toolbar.restore_raw.tooltip")
        deleteButton?.title = L10n.tr("common.delete")
        clearButton?.title = L10n.tr("common.clear")
        clearButton?.toolTip = L10n.tr("history.toolbar.clear.tooltip")
        timeColumn?.title = L10n.tr("history.col.time")
        statusColumn?.title = L10n.tr("history.col.status")
        rawColumn?.title = L10n.tr("history.col.raw")
        finalColumn?.title = L10n.tr("history.col.final")
        emptyLabel?.stringValue = L10n.tr("history.empty.title")
        emptyDetailLabel?.stringValue = L10n.tr("history.empty.detail")
        tableView?.reloadData()
        updateEmptyState()
    }

    @objc private func historyUpdated() {
        loadHistory()
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("history.clear_alert.title")
        alert.informativeText = L10n.tr("history.clear_alert.message")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.tr("common.clear"))
        alert.addButton(withTitle: L10n.tr("common.cancel"))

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
            originalTitle: L10n.tr("common.copy_raw"),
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
        let target = record.targetApplication.map { L10n.fmt("history.diff.target_app", $0) } ?? ""
        let note = record.processingNote.map { L10n.fmt("history.diff.processing_note", $0) } ?? ""
        let failure = record.failureDescription.map { L10n.fmt("history.diff.failure_desc", $0) } ?? ""
        let cloudValidation: String
        if let status = record.cloudValidationStatus {
            let cloudText = record.cloudValidatedText.map { L10n.fmt("history.diff.cloud_text", $0) } ?? ""
            cloudValidation = L10n.fmt("history.diff.cloud_validation", status.displayName, cloudText)
        } else {
            cloudValidation = ""
        }
        let timings: String
        if record.stageDurations.isEmpty {
            timings = ""
        } else {
            let summary = record.stageDurations
                .sorted(by: { $0.key < $1.key })
                .map { L10n.fmt("history.diff.timings.ms", $0.key, $0.value) }
                .joined(separator: " · ")
            timings = L10n.fmt("history.diff.timings", summary)
        }

        let alert = NSAlert()
        alert.messageText = L10n.fmt("history.diff.alert.title", record.deliveryStatus.displayName)
        alert.informativeText = L10n.fmt(
            "history.diff.alert.message",
            record.rawText.isEmpty ? L10n.tr("history.diff.pending_recovery") : record.rawText,
            record.finalText.isEmpty ? L10n.tr("history.diff.pending_recovery") : record.finalText,
            diffText,
            record.cleanupLevel.displayName,
            record.scenario.displayName,
            target,
            note,
            failure,
            cloudValidation,
            timings
        )
        alert.addButton(withTitle: L10n.tr("history.diff.button.correct_and_learn"))
        alert.addButton(withTitle: L10n.tr("common.copy_final"))
        alert.addButton(withTitle: L10n.tr("common.copy_raw"))
        let canCopyCloudValidation = !(record.cloudValidatedText?.isEmpty ?? true)
        let canRequestCloudLearning = record.cloudValidationStatus == .differs && canCopyCloudValidation
        var copyCloudButtonIndex: Int?
        if canCopyCloudValidation {
            alert.addButton(withTitle: L10n.tr("history.diff.button.copy_cloud"))
            copyCloudButtonIndex = 3
        }
        var cloudLearningButtonIndex: Int?
        if canRequestCloudLearning {
            alert.addButton(withTitle: L10n.tr("history.diff.button.cloud_learning"))
            cloudLearningButtonIndex = 4
        }
        alert.addButton(withTitle: L10n.tr("common.close"))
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
        alert.messageText = L10n.tr("history.learn.title")
        alert.informativeText = L10n.tr("history.learn.message")
        alert.addButton(withTitle: L10n.tr("history.learn.add_to_dict"))
        alert.addButton(withTitle: L10n.tr("common.cancel"))

        let sourceField = NSTextField(string: "")
        sourceField.placeholderString = L10n.tr("history.learn.source_placeholder")
        let replacementField = NSTextField(string: "")
        replacementField.placeholderString = L10n.tr("history.learn.replacement_placeholder")
        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 7
        form.addArrangedSubview(makeCorrectionField(label: L10n.tr("history.learn.source_label"), field: sourceField))
        form.addArrangedSubview(makeCorrectionField(label: L10n.tr("history.learn.replacement_label"), field: replacementField))
        alert.accessoryView = form

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let source = ReplacementRulePolicy.normalizedTerm(sourceField.stringValue)
        let replacement = ReplacementRulePolicy.normalizedTerm(replacementField.stringValue)
        if let validationMessage = ReplacementRulePolicy.validationMessage(original: source, replacement: replacement) {
            presentLearningError(validationMessage)
            return
        }
        guard ReplacementDictionary.shared.upsertConfirmedRule(original: source, replacement: replacement) != nil else {
            presentLearningError(L10n.tr("history.learn.save_failed"))
            return
        }

        var updatedRecord = record
        let note = L10n.fmt("history.learn.record_note", source, replacement)
        updatedRecord.processingNote = [record.processingNote, note]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        TranscriptionHistory.shared.update(updatedRecord)

        let confirmation = NSAlert()
        confirmation.messageText = L10n.tr("history.learn.done.title")
        confirmation.informativeText = L10n.fmt("history.learn.done.message", source, replacement)
        confirmation.addButton(withTitle: L10n.tr("common.ok"))
        confirmation.runModal()
    }

    private func makeCorrectionField(label: String, field: NSTextField) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        let title = NSTextField(labelWithString: label)
        title.setContentHuggingPriority(.required, for: .horizontal)
        title.widthAnchor.constraint(equalToConstant: 104).isActive = true
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        row.addArrangedSubview(title)
        row.addArrangedSubview(field)
        return row
    }

    private func presentLearningError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("history.learn.error.title")
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.tr("common.ok"))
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
        guard !segments.isEmpty else { return L10n.tr("history.diff.unchanged") }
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
        originalTitle: String? = nil,
        originalSymbolName: String = "doc.on.doc"
    ) {
        let resolvedOriginalTitle = originalTitle ?? L10n.tr("common.copy_final")
        guard let targetButton = button ?? copyButton else { return }
        copyFeedbackWorkItem?.cancel()
        activeCopyFeedbackReset?()

        targetButton.title = L10n.tr("common.copied")
        targetButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: L10n.tr("common.copied"))
        targetButton.contentTintColor = .systemGreen

        let restore: () -> Void = { [weak targetButton] in
            targetButton?.title = resolvedOriginalTitle
            targetButton?.image = NSImage(systemSymbolName: originalSymbolName, accessibilityDescription: resolvedOriginalTitle)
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
