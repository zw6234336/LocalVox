import Cocoa
import UniformTypeIdentifiers

final class SnippetWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: VoiceSnippetStore
    private var snippets: [VoiceSnippet] = []
    private var tableView: NSTableView!
    private var titleLabel: NSTextField!
    private var hintLabel: NSTextField!
    private var countLabel: NSTextField!
    private var triggerColumn: NSTableColumn!
    private var contentColumn: NSTableColumn!
    private var addButton: NSButton!
    private var editButton: NSButton!
    private var deleteButton: NSButton!
    private var importButton: NSButton!
    private var exportButton: NSButton!

    convenience init(store: VoiceSnippetStore = .shared) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 440),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("snippets.window.title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unifiedCompact
        window.minSize = NSSize(width: 680, height: 320)
        window.isReleasedWhenClosed = false
        self.init(window: window, store: store)
        setupUI()
        reload()
    }

    private init(window: NSWindow, store: VoiceSnippetStore) {
        self.store = store
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let contentView = window?.contentView else { return }
        let padding: CGFloat = 20
        let width: CGFloat = 720

        titleLabel = NSTextField(labelWithString: L10n.tr("snippets.header.title"))
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.frame = NSRect(x: padding, y: 390, width: 290, height: 26)
        titleLabel.autoresizingMask = [.maxXMargin, .minYMargin]
        contentView.addSubview(titleLabel)

        countLabel = NSTextField(labelWithString: "")
        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        countLabel.frame = NSRect(x: padding, y: 370, width: 320, height: 17)
        countLabel.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(countLabel)

        addButton = makeButton(title: L10n.tr("common.add"), symbol: "plus", action: #selector(addSnippet))
        addButton.frame = NSRect(x: width - padding - 68, y: 388, width: 68, height: 28)
        contentView.addSubview(addButton)

        editButton = makeButton(title: L10n.tr("common.edit"), symbol: "pencil", action: #selector(editSelected))
        editButton.frame = NSRect(x: width - padding - 68 - 70, y: 388, width: 66, height: 28)
        contentView.addSubview(editButton)

        deleteButton = makeButton(title: L10n.tr("common.delete"), symbol: "trash", action: #selector(deleteSelected))
        deleteButton.frame = NSRect(x: width - padding - 68 - 70 - 76, y: 388, width: 72, height: 28)
        deleteButton.contentTintColor = .systemRed
        contentView.addSubview(deleteButton)

        importButton = makeButton(title: L10n.tr("snippets.button.import"), symbol: "square.and.arrow.down", action: #selector(importSnippets))
        importButton.frame = NSRect(x: width - padding - 68 - 70 - 76 - 80, y: 388, width: 76, height: 28)
        importButton.toolTip = L10n.tr("snippets.button.import.tooltip")
        contentView.addSubview(importButton)

        exportButton = makeButton(title: L10n.tr("snippets.button.export"), symbol: "square.and.arrow.up", action: #selector(exportSnippets))
        exportButton.frame = NSRect(x: width - padding - 68 - 70 - 76 - 80 - 80, y: 388, width: 76, height: 28)
        exportButton.toolTip = L10n.tr("snippets.button.export.tooltip")
        contentView.addSubview(exportButton)

        hintLabel = NSTextField(labelWithString: L10n.tr("snippets.hint"))
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.frame = NSRect(x: padding, y: 346, width: width - padding * 2, height: 16)
        hintLabel.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(hintLabel)

        let scroll = NSScrollView(frame: NSRect(x: padding, y: padding, width: width - padding * 2, height: 312))
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        scroll.autoresizingMask = [.width, .height]
        tableView = NSTableView()
        tableView.delegate = self
        tableView.dataSource = self
        tableView.rowHeight = 42
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = false

        triggerColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("trigger"))
        triggerColumn.title = L10n.tr("snippets.col.trigger")
        triggerColumn.width = 190
        triggerColumn.minWidth = 120
        tableView.addTableColumn(triggerColumn)
        contentColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("content"))
        contentColumn.title = L10n.tr("snippets.col.content")
        contentColumn.width = 460
        contentColumn.minWidth = 220
        tableView.addTableColumn(contentColumn)
        scroll.documentView = tableView
        contentView.addSubview(scroll)

        for button in [addButton, editButton, deleteButton, importButton, exportButton] {
            button?.autoresizingMask = [.minXMargin, .minYMargin]
        }
    }

    private func reload() {
        snippets = store.snippets
        tableView?.reloadData()
        countLabel?.stringValue = snippets.isEmpty ? L10n.tr("snippets.count.empty") : L10n.fmt("snippets.count.nonempty", snippets.count)
        updateSelectionState()
    }

    func reloadLocalizedUI() {
        window?.title = L10n.tr("snippets.window.title")
        titleLabel?.stringValue = L10n.tr("snippets.header.title")
        addButton?.title = L10n.tr("common.add")
        editButton?.title = L10n.tr("common.edit")
        deleteButton?.title = L10n.tr("common.delete")
        importButton?.title = L10n.tr("snippets.button.import")
        importButton?.toolTip = L10n.tr("snippets.button.import.tooltip")
        exportButton?.title = L10n.tr("snippets.button.export")
        exportButton?.toolTip = L10n.tr("snippets.button.export.tooltip")
        hintLabel?.stringValue = L10n.tr("snippets.hint")
        triggerColumn?.title = L10n.tr("snippets.col.trigger")
        contentColumn?.title = L10n.tr("snippets.col.content")
        reload()
    }

    private func updateSelectionState() {
        let selected = selectedSnippet != nil
        editButton?.isEnabled = selected
        deleteButton?.isEnabled = selected
    }

    @objc private func addSnippet() {
        presentEditor(existing: nil)
    }

    @objc private func editSelected() {
        guard let selectedSnippet else { return }
        presentEditor(existing: selectedSnippet)
    }

    @objc private func deleteSelected() {
        guard let selectedSnippet else { return }
        let alert = NSAlert()
        alert.messageText = L10n.tr("snippets.delete.title")
        alert.informativeText = L10n.fmt("snippets.delete.message", selectedSnippet.trigger)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.tr("common.delete"))
        alert.addButton(withTitle: L10n.tr("common.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.remove(id: selectedSnippet.id)
        reload()
    }

    @objc private func importSnippets() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            let confirmation = NSAlert()
            confirmation.messageText = L10n.tr("snippets.import.title")
            confirmation.informativeText = L10n.fmt("snippets.import.message", self.snippets.count)
            confirmation.alertStyle = .warning
            confirmation.addButton(withTitle: L10n.tr("common.replace"))
            confirmation.addButton(withTitle: L10n.tr("common.cancel"))
            guard confirmation.runModal() == .alertFirstButtonReturn else { return }
            do {
                let data = try Data(contentsOf: url)
                try self.store.replaceFromImport(data)
                self.reload()
            } catch {
                self.showError(error)
            }
        }
    }

    @objc private func exportSnippets() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "LocalVox-Snippets.json"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                try self.store.exportData().write(to: url, options: .atomic)
            } catch {
                self.showError(error)
            }
        }
    }

    private func presentEditor(existing: VoiceSnippet?) {
        let alert = NSAlert()
        alert.messageText = existing == nil ? L10n.tr("snippets.editor.title.add") : L10n.tr("snippets.editor.title.edit")
        alert.informativeText = L10n.tr("snippets.editor.message")
        alert.addButton(withTitle: L10n.tr("common.save"))
        alert.addButton(withTitle: L10n.tr("common.cancel"))

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 138))
        let triggerField = NSTextField(frame: NSRect(x: 86, y: 106, width: 290, height: 24))
        triggerField.placeholderString = L10n.tr("snippets.editor.placeholder")
        triggerField.stringValue = existing?.trigger ?? ""
        accessory.addSubview(triggerField)

        let contentScroll = NSScrollView(frame: NSRect(x: 86, y: 6, width: 290, height: 90))
        contentScroll.hasVerticalScroller = true
        contentScroll.borderType = .bezelBorder
        let contentView = NSTextView(frame: NSRect(x: 0, y: 0, width: 288, height: 88))
        contentView.isRichText = false
        contentView.font = .systemFont(ofSize: 13)
        contentView.isAutomaticQuoteSubstitutionEnabled = false
        contentView.isAutomaticDashSubstitutionEnabled = false
        contentView.string = existing?.content ?? ""
        contentScroll.documentView = contentView
        accessory.addSubview(contentScroll)

        accessory.addSubview(makeAccessoryLabel(L10n.tr("snippets.editor.trigger_label"), y: 108))
        accessory.addSubview(makeAccessoryLabel(L10n.tr("snippets.editor.content_label"), y: 76))
        alert.accessoryView = accessory

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            if let existing {
                try store.update(existing, trigger: triggerField.stringValue, content: contentView.string)
            } else {
                try store.add(trigger: triggerField.stringValue, content: contentView.string)
            }
            reload()
        } catch {
            showError(error)
        }
    }

    private func makeAccessoryLabel(_ text: String, y: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.alignment = .right
        label.font = .systemFont(ofSize: 12)
        label.frame = NSRect(x: 0, y: y, width: 80, height: 20)
        return label
    }

    private func showError(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.runModal()
    }

    private var selectedSnippet: VoiceSnippet? {
        let row = tableView.selectedRow
        guard row >= 0 && row < snippets.count else { return nil }
        return snippets[row]
    }

    private func makeButton(title: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageLeading
        return button
    }

    func numberOfRows(in tableView: NSTableView) -> Int { snippets.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row < snippets.count else { return nil }
        switch tableColumn?.identifier.rawValue {
        case "trigger": return snippets[row].trigger
        case "content": return snippets[row].content
        default: return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateSelectionState()
    }

    func tableView(_ tableView: NSTableView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn: NSTableColumn?, row: Int, mouseLocation: NSPoint) -> String {
        guard row < snippets.count else { return "" }
        return tableColumn?.identifier.rawValue == "content" ? snippets[row].content : snippets[row].trigger
    }
}
