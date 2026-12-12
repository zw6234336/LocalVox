import Cocoa

final class LearningWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: CorrectionLearningStore
    private var suggestions: [CorrectionSuggestion] = []
    private var tableView: NSTableView!
    private var titleLabel: NSTextField!
    private var hintLabel: NSTextField!
    private var countLabel: NSTextField!
    private var sourceColumn: NSTableColumn!
    private var replacementColumn: NSTableColumn!
    private var originColumn: NSTableColumn!
    private var countColumn: NSTableColumn!
    private var acceptButton: NSButton!
    private var dismissButton: NSButton!
    private var clearButton: NSButton!

    convenience init(store: CorrectionLearningStore = .shared) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 420),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("learning.window.title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unifiedCompact
        window.minSize = NSSize(width: 580, height: 320)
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
        let width: CGFloat = 660

        titleLabel = NSTextField(labelWithString: L10n.tr("learning.header.title"))
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.frame = NSRect(x: padding, y: 370, width: 320, height: 26)
        titleLabel.autoresizingMask = [.maxXMargin, .minYMargin]
        contentView.addSubview(titleLabel)

        countLabel = NSTextField(labelWithString: "")
        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        countLabel.frame = NSRect(x: padding, y: 350, width: 360, height: 17)
        countLabel.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(countLabel)

        acceptButton = makeButton(title: L10n.tr("learning.button.accept"), symbol: "checkmark", action: #selector(acceptSelected))
        acceptButton.frame = NSRect(x: width - padding - 100, y: 368, width: 100, height: 28)
        contentView.addSubview(acceptButton)
        dismissButton = makeButton(title: L10n.tr("learning.button.dismiss"), symbol: "xmark", action: #selector(dismissSelected))
        dismissButton.frame = NSRect(x: width - padding - 100 - 82, y: 368, width: 78, height: 28)
        contentView.addSubview(dismissButton)
        clearButton = makeButton(title: L10n.tr("common.clear"), symbol: "trash.slash", action: #selector(clearSuggestions))
        clearButton.frame = NSRect(x: width - padding - 100 - 82 - 72, y: 368, width: 68, height: 28)
        clearButton.contentTintColor = .systemRed
        contentView.addSubview(clearButton)

        hintLabel = NSTextField(labelWithString: L10n.tr("learning.hint"))
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.frame = NSRect(x: padding, y: 326, width: width - padding * 2, height: 16)
        hintLabel.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(hintLabel)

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
        sourceColumn = addColumn(id: "source", title: L10n.tr("learning.col.source"), width: 185, minWidth: 120)
        replacementColumn = addColumn(id: "replacement", title: L10n.tr("learning.col.replacement"), width: 195, minWidth: 130)
        originColumn = addColumn(id: "origin", title: L10n.tr("learning.col.origin"), width: 110, minWidth: 82)
        countColumn = addColumn(id: "count", title: L10n.tr("learning.col.count"), width: 70, minWidth: 56)
        scroll.documentView = tableView
        contentView.addSubview(scroll)

        for button in [acceptButton, dismissButton, clearButton] {
            button?.autoresizingMask = [.minXMargin, .minYMargin]
        }
    }

    private func addColumn(id: String, title: String, width: CGFloat, minWidth: CGFloat) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        column.minWidth = minWidth
        tableView.addTableColumn(column)
        return column
    }

    func reload() {
        suggestions = store.suggestions
        tableView?.reloadData()
        countLabel?.stringValue = suggestions.isEmpty ? L10n.tr("learning.count.empty") : L10n.fmt("learning.count.nonempty", suggestions.count)
        clearButton?.isEnabled = !suggestions.isEmpty
        updateSelectionState()
    }

    func reloadLocalizedUI() {
        window?.title = L10n.tr("learning.window.title")
        titleLabel?.stringValue = L10n.tr("learning.header.title")
        hintLabel?.stringValue = L10n.tr("learning.hint")
        acceptButton?.title = L10n.tr("learning.button.accept")
        dismissButton?.title = L10n.tr("learning.button.dismiss")
        clearButton?.title = L10n.tr("common.clear")
        sourceColumn?.title = L10n.tr("learning.col.source")
        replacementColumn?.title = L10n.tr("learning.col.replacement")
        originColumn?.title = L10n.tr("learning.col.origin")
        countColumn?.title = L10n.tr("learning.col.count")
        reload()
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
            alert.messageText = L10n.tr("learning.overwrite.title")
            alert.informativeText = L10n.fmt("learning.overwrite.message", suggestion.source, existing.replacement, suggestion.replacement)
            alert.alertStyle = .warning
            alert.addButton(withTitle: L10n.tr("learning.overwrite.button.replace"))
            alert.addButton(withTitle: L10n.tr("common.cancel"))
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
        alert.messageText = L10n.tr("learning.clear.title")
        alert.informativeText = L10n.tr("learning.clear.message")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.tr("common.clear"))
        alert.addButton(withTitle: L10n.tr("common.cancel"))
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
        case "count": return L10n.fmt("learning.cell.occurrences", suggestion.occurrences)
        default: return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateSelectionState()
    }
}
