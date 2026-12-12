import Cocoa
import UniformTypeIdentifiers

final class SnippetWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: VoiceSnippetStore
    private var snippets: [VoiceSnippet] = []
    private var tableView: NSTableView!
    private var countLabel: NSTextField!
    private var editButton: NSButton!
    private var deleteButton: NSButton!

    convenience init(store: VoiceSnippetStore = .shared) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 440),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "文本片段"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unifiedCompact
        window.minSize = NSSize(width: 640, height: 320)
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
        let width: CGFloat = 680

        let title = NSTextField(labelWithString: "本地文本片段")
        title.font = .systemFont(ofSize: 20, weight: .bold)
        title.frame = NSRect(x: padding, y: 390, width: 240, height: 26)
        title.autoresizingMask = [.maxXMargin, .minYMargin]
        contentView.addSubview(title)

        countLabel = NSTextField(labelWithString: "")
        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        countLabel.frame = NSRect(x: padding, y: 370, width: 420, height: 17)
        countLabel.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(countLabel)

        let addButton = makeButton(title: "添加", symbol: "plus", action: #selector(addSnippet))
        addButton.frame = NSRect(x: width - padding - 58, y: 388, width: 58, height: 28)
        contentView.addSubview(addButton)

        editButton = makeButton(title: "编辑", symbol: "pencil", action: #selector(editSelected))
        editButton.frame = NSRect(x: width - padding - 58 - 64, y: 388, width: 60, height: 28)
        contentView.addSubview(editButton)

        deleteButton = makeButton(title: "删除", symbol: "trash", action: #selector(deleteSelected))
        deleteButton.frame = NSRect(x: width - padding - 58 - 64 - 64, y: 388, width: 60, height: 28)
        deleteButton.contentTintColor = .systemRed
        contentView.addSubview(deleteButton)

        let importButton = makeButton(title: "导入", symbol: "square.and.arrow.down", action: #selector(importSnippets))
        importButton.frame = NSRect(x: width - padding - 58 - 64 - 64 - 64, y: 388, width: 60, height: 28)
        importButton.toolTip = "用 JSON 文件替换当前片段"
        contentView.addSubview(importButton)

        let exportButton = makeButton(title: "导出", symbol: "square.and.arrow.up", action: #selector(exportSnippets))
        exportButton.frame = NSRect(x: width - padding - 58 - 64 - 64 - 64 - 64, y: 388, width: 60, height: 28)
        exportButton.toolTip = "导出为 JSON 文件"
        contentView.addSubview(exportButton)

        let hint = NSTextField(labelWithString: "说出与触发短语完全一致的话即可展开；片段永远在本机处理，且不会再被 AI 改写。")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: padding, y: 346, width: width - padding * 2, height: 16)
        hint.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(hint)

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

        let triggerColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("trigger"))
        triggerColumn.title = "触发短语"
        triggerColumn.width = 180
        triggerColumn.minWidth = 120
        tableView.addTableColumn(triggerColumn)
        let contentColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("content"))
        contentColumn.title = "展开内容"
        contentColumn.width = 430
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
        countLabel?.stringValue = snippets.isEmpty ? "尚无片段。添加后即可用语音触发。" : "共 \(snippets.count) 个片段 · 本机保存"
        updateSelectionState()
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
        alert.messageText = "删除文本片段？"
        alert.informativeText = "“\(selectedSnippet.trigger)”将不再展开。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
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
            confirmation.messageText = "替换全部文本片段？"
            confirmation.informativeText = "导入会用文件中的片段替换当前 \(self.snippets.count) 个本地片段。"
            confirmation.alertStyle = .warning
            confirmation.addButton(withTitle: "替换")
            confirmation.addButton(withTitle: "取消")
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
        alert.messageText = existing == nil ? "添加文本片段" : "编辑文本片段"
        alert.informativeText = "触发短语必须唯一；展开内容会原样插入（支持多行）。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 138))
        let triggerField = NSTextField(frame: NSRect(x: 86, y: 106, width: 290, height: 24))
        triggerField.placeholderString = "例如：插入周报模板"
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

        accessory.addSubview(makeAccessoryLabel("触发短语：", y: 108))
        accessory.addSubview(makeAccessoryLabel("展开内容：", y: 76))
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
