import AlloyApp
import ChillItCore
import Foundation

@MainActor
final class WorkspaceWindow {
    let root = OverlayHost()

    private struct OpenDocument {
        var saved: WorkspaceDocument
        let editor: CodeEditorWidget
        var text: String
        var isDirty: Bool { !text.utf8.elementsEqual(saved.text.utf8) }
    }

    private let context: AlloyAppContext
    private let renderer: TextRenderer
    private let input: WidgetInputHandler
    private let io = WorkspaceIO()
    private let background = RectangleWidget()
    private let editorArea = ZStackWidget()
    private let pathField: TextField
    private let browser: TreeViewWidget
    private let tabs: EditorTabBar
    private let status: IDEStatusBar
    private var folder: URL?
    private var documents: [String: OpenDocument] = [:]
    private var displayedID: String?
    private var nextOpenRequest = 0
    private var opening = false
    private var saving: Set<String> = []
    private var appearance: Appearance

    init(context: AlloyAppContext, renderer: TextRenderer, appearance: Appearance) {
        self.context = context
        self.renderer = renderer
        self.input = context.inputHandler
        self.appearance = appearance
        pathField = TextField(textRenderer: renderer, placeholder: "File or folder path")
        browser = TreeViewWidget(textRenderer: renderer)
        tabs = EditorTabBar(textRenderer: renderer)
        status = IDEStatusBar(textRenderer: renderer)
        status.statusText = "Enter a file or folder path to start."

        let open = ButtonWidget("Open") { [weak self] in
            guard let self else { return }
            self.open(path: self.pathField.text)
        }
        let up = ButtonWidget("Up") { [weak self] in self?.openParent() }
        let save = ButtonWidget("Save") { [weak self] in self?.saveSelected() }
        let theme = ButtonWidget("Toggle theme") { [weak self] in self?.toggleTheme() }
        let toolbar = HStackWidget(alignment: .center, spacing: 8) {
            pathField.frame(maxWidth: .infinity)
            open
            up
            save
            theme
        }
        let editorPane = VStackWidget {
            tabs.frame(maxWidth: .infinity)
            WorkspaceFill(editorArea)
        }
        let split = SplitViewWidget(axis: .horizontal, fraction: 0.25, first: browser, second: editorPane)
        split.minFirst = 140
        split.minSecond = 280

        root.addChild(background)
        root.addChild(VStackWidget(spacing: 4) {
            toolbar.padding(6).frame(maxWidth: .infinity)
            WorkspaceFill(split)
            status.frame(maxWidth: .infinity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity))
        applyTheme()

        pathField.onSubmit = { [weak self] in self?.open(path: $0) }
        browser.onSelect = { [weak self] id in
            guard let url = id.base as? URL else { return }
            self?.open(url)
        }
        tabs.onSelect = { [weak self] in self?.display($0) }
        tabs.onClose = { [weak self] id in
            guard let self else { return }
            self.documents.removeValue(forKey: id)
            if self.displayedID == id { self.display(self.tabs.selectedID) }
        }

        let shortcuts = ShortcutManager()
        shortcuts.register(id: "open", title: "Open Path", shortcut: KeyChord(.character("o"), modifiers: .primary)) {
            [weak self] in
            guard let self else { return }
            self.input.becomeFirstResponder(self.pathField)
            self.pathField.selectAll()
        }
        shortcuts.register(id: "save", title: "Save", shortcut: KeyChord(.character("s"), modifiers: .primary)) {
            [weak self] in self?.saveSelected()
        }
        input.globalKeyInterceptor = { shortcuts.handleKey($0) }
    }

    func open(path: String) {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    }

    func update() {
        for completion in io.drain() {
            switch completion {
            case .opened(let request, let result):
                guard request == nextOpenRequest else { continue }
                opening = false
                switch result {
                case .success(.directory(let url, let entries)):
                    showFolder(url, entries: entries)
                case .success(.document(let document)):
                    showDocument(document)
                case .failure(let error):
                    status.statusText = error.localizedDescription
                }
            case .saved(let id, let result):
                saving.remove(id)
                switch result {
                case .success(let document):
                    documents[id]?.saved = document
                    updateTab(id)
                    status.statusText = "Saved \(document.url.lastPathComponent)"
                case .failure(let error):
                    status.statusText = error.localizedDescription
                }
            }
        }
        if opening || !saving.isEmpty { root.requestAnimationTick() }
    }

    private func open(_ url: URL) {
        nextOpenRequest += 1
        opening = true
        status.statusText = "Opening \(url.lastPathComponent)…"
        io.open(url, request: nextOpenRequest)
    }

    private func openParent() {
        guard let folder else { return }
        let parent = folder.deletingLastPathComponent()
        guard parent != folder else { return }
        open(parent)
    }

    private func showFolder(_ url: URL, entries: [WorkspaceEntry]) {
        folder = url
        pathField.text = url.path(percentEncoded: false)
        browser.nodes = entries.map {
            .init(id: $0.url, title: $0.url.lastPathComponent + ($0.isDirectory ? "/" : ""))
        }
        status.statusText = "\(url.lastPathComponent) · \(entries.count) items"
    }

    private func showDocument(_ document: WorkspaceDocument) {
        let id = document.url.path(percentEncoded: false)
        if documents[id] == nil {
            let editor = CodeEditorWidget(textRenderer: renderer, text: document.text)
            editor.highlighter = ChillHighlighter.make(for: SourceLanguage(fileName: document.url.lastPathComponent))
            editor.onChange = { [weak self] text in
                guard let self else { return }
                self.documents[id]?.text = text
                self.updateTab(id)
            }
            editor.onCursorChange = { [weak self] line, column in
                self?.updatePosition(line: line, column: column)
            }
            documents[id] = OpenDocument(saved: document, editor: editor, text: document.text)
            tabs.openTab(EditorTabItem(id: id, title: document.url.lastPathComponent, icon: .file))
        } else {
            tabs.selectTab(id: id)
        }
        status.statusText = id
    }

    private func display(_ id: String?) {
        guard displayedID != id else { return }
        displayedID = id
        editorArea.removeAllChildren()
        if let id, let document = documents[id] {
            editorArea.addChild(document.editor.frame(maxWidth: .infinity, maxHeight: .infinity))
            input.becomeFirstResponder(document.editor)
            updatePosition(line: document.editor.cursorLine, column: document.editor.cursorColumn)
            status.statusText = id
        } else {
            input.resignFirstResponder()
            updatePosition(line: 0, column: 0)
            status.statusText = "No open file."
        }
    }

    private func updatePosition(line: Int, column: Int) {
        status.cursorLine = line + 1
        status.cursorColumn = column + 1
    }

    private func updateTab(_ id: String) {
        guard let document = documents[id],
              let index = tabs.tabs.firstIndex(where: { $0.id == id }) else { return }
        let dirty = document.isDirty
        var items = tabs.tabs
        guard items[index].isDirty != dirty else { return }
        items[index].isDirty = dirty
        items[index].isClosable = !dirty
        tabs.setTabs(items, selectedID: tabs.selectedID)
    }

    private func saveSelected() {
        guard let id = displayedID, let document = documents[id], document.isDirty,
              saving.insert(id).inserted else { return }
        io.save(document.saved, id: id, text: document.text)
        status.statusText = "Saving \(document.saved.url.lastPathComponent)…"
    }

    private func toggleTheme() {
        appearance = appearance.toggled
        appearance.save()
        applyTheme()
    }

    private func applyTheme() {
        let palette = ChillPalette.of(appearance)
        root.themeOverride = palette.widgetTheme
        background.color = palette.panel
        context.renderer.clearColor = palette.clearColor
        context.setDarkTitleBar(appearance == .dark)
    }
}

private final class WorkspaceFill: Widget {
    private let content: Widget

    init(_ content: Widget) {
        self.content = content
        super.init()
        addChild(content)
    }

    override var flexibleSpace: Bool { true }
    override var fillsCrossAxis: Bool { true }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        content.frame = bounds
        content.layout()
    }
}
