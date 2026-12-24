import AlloyApp
import ChillItCore
import Foundation

/// The IDE with a chat in the middle: chats by project on the left, the files the shown one changed on the right.
final class ChatModeView: Widget {
    let sidebar: ChatSidebar
    let changes: ChatChangesPane
    private let host = ChatHost()
    private let columns: SplitViewWidget
    private let inner: SplitViewWidget
    private var changesFraction: CGFloat = 0.58
    /// The user closed the changes; they come back with the button above the chat.
    private(set) var hidesChanges = false

    init(renderer: TextRenderer, library: ChatLibrary) {
        sidebar = ChatSidebar(renderer: renderer, library: library)
        changes = ChatChangesPane(renderer: renderer)
        inner = SplitViewWidget(axis: .horizontal, fraction: 1, first: Island(host, cornerRadius: 10), second: Island(changes, cornerRadius: 10))
        columns = SplitViewWidget(axis: .horizontal, fraction: 0.16, first: Island(sidebar, cornerRadius: 10), second: inner)
        super.init()
        for split in [columns, inner] {
            split.dividerThickness = 6
            split.dividerLineThickness = 0
            split.dividerColor = .zero
        }
        columns.minFirst = 230
        columns.minSecond = 380
        inner.minFirst = 360
        changes.onClose = { [weak self] in self?.showChanges(false) }
        addChild(columns)
        layoutChanges()
    }

    var showsChanges: Bool { !changes.files.isEmpty && !hidesChanges }

    func showChanges(_ show: Bool) {
        hidesChanges = !show
        layoutChanges()
    }

    /// The column takes room only when there is something in it.
    private func layoutChanges() {
        if inner.fraction < 1 { changesFraction = inner.fraction }
        inner.minSecond = showsChanges ? 300 : 0
        inner.dividerThickness = showsChanges ? 6 : 0
        inner.fraction = showsChanges ? changesFraction : 1
        setNeedsLayout()
    }

    func attach(_ pane: AIPane) { host.show(pane) }

    /// Called every frame while the mode is on.
    func update(_ chat: ChatSession) {
        sidebar.update()
        if changes.update(chat) { layoutChanges() }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        columns.frame = bounds
        columns.layout()
    }
}

/// Holds the chat while it is in the middle; in the other mode it lives in the right panel.
private final class ChatHost: Widget {
    func show(_ pane: AIPane) {
        pane.removeFromParent()
        addChild(pane)
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        for child in children {
            child.isHitTestVisible = true
            child.frame = bounds
            child.layout()
        }
    }
}

/// The files a chat changed, from before its first step to after the last one, with the diff of the selected one.
final class ChatChangesPane: Widget {
    var onClose: () -> Void = {}
    var onOpenFile: (_ path: String, _ line: Int?) -> Void = { _, _ in }
    var onUndo: (ChatFileChange) -> Void = { _ in }
    var onFileMenu: (ChatFileChange, CGPoint) -> Void = { _, _ in }

    private(set) var files: [ChatFileChange] = []
    private(set) var selected: String?
    private(set) var viewer: DiffViewerWidget?
    private var chatID: UUID?
    private var seen: [String] = []
    private let renderer: TextRenderer
    private let title: Label
    private let added: Label
    private let removed: Label
    private let closeButton: IconButton
    private let divider = Surface(.divider)
    private let diffDivider = Surface(.divider)
    private let list: VirtualListWidget
    private static let rowHeight: CGFloat = 28

    init(renderer: TextRenderer) {
        self.renderer = renderer
        let bold = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        title = Label(bold, L("Changes"), size: 13)
        added = Label(bold, "", size: 12)
        removed = Label(bold, "", size: 12)
        closeButton = IconButton(.close, glyph: "close", side: 24, iconSize: 12, accessibility: L("Hide changes")) {}
        list = VirtualListWidget(itemCount: 0, rowHeight: Self.rowHeight, rowSpacing: 0) { _ in Widget() }
        super.init()
        clipsToBounds = true
        for w in [title, added, removed] { w.isHitTestVisible = false }
        for w in [title, added, removed, closeButton, divider, list, diffDivider] as [Widget] { addChild(w) }
        closeButton.onPress = { [weak self] in self?.onClose() }
    }

    /// Takes over what the chat changed; true when the list looks different.
    func update(_ chat: ChatSession) -> Bool {
        let changes = chat.entries.filter { !$0.undone }.flatMap(\.changes)
        let ids = changes.map(\.id)
        guard chat.id != chatID || ids != seen else { return false }
        if chat.id != chatID { selected = nil; files = [] }
        chatID = chat.id
        seen = ids
        files = ChatFileChange.files(changes, known: files)
        title.string = files.isEmpty ? L("Changes") : L("Changes · \(files.count)")
        if !files.contains(where: { $0.path == selected }) { selected = files.first?.path }
        reload()
        return true
    }

    func select(_ path: String) {
        guard path != selected, files.contains(where: { $0.path == path }) else { return }
        selected = path
        reload()
    }

    private func reload() {
        list.reloadData(itemCount: files.count) { [weak self] index in self?.makeRow(index) ?? Widget() }
        if let file = files.first(where: { $0.path == selected }) {
            if let viewer, viewer.path == file.path {
                viewer.update(rawDiff: file.diff)
            } else {
                viewer?.removeFromParent()
                let next = DiffViewerWidget(renderer: renderer, path: file.path, rawDiff: file.diff, comparison: .chat, isCompact: true)
                next.onOpenFile = { [weak self] line in self?.onOpenFile(file.path, line) }
                addChild(next)
                viewer = next
            }
        } else {
            viewer?.removeFromParent()
            viewer = nil
        }
        setNeedsLayout()
    }

    private func makeRow(_ index: Int) -> Widget {
        guard files.indices.contains(index) else { return Widget() }
        let file = files[index]
        let row = ChatFileRow(renderer: renderer, file: file, isSelected: file.path == selected)
        row.onPress = { [weak self] in self?.select(file.path) }
        row.onOpen = { [weak self] in if file.kind != .deleted { self?.onOpenFile(file.path, nil) } }
        row.onUndo = { [weak self] in self?.onUndo(file) }
        row.onContextMenu = { [weak self] in self?.onFileMenu(file, $0) }
        return row
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme), w = bounds.width
        let titleW = title.layoutSize(CGSize(width: max(0, w - 60), height: 38)).width
        title.frame = CGRect(x: 12, y: 0, width: titleW, height: 38)
        let plus = files.reduce(0) { $0 + $1.added }, minus = files.reduce(0) { $0 + $1.removed }
        added.spans = [TextSpan(plus > 0 ? "+\(plus)" : "", color: palette.success)]
        removed.spans = [TextSpan(minus > 0 ? "−\(minus)" : "", color: palette.danger)]
        var x = title.frame.maxX + 10
        for label in [added, removed] {
            let width = ceil(label.layoutSize(CGSize(width: 90, height: 38)).width)
            label.frame = CGRect(x: x, y: 0, width: width + 1, height: 38)
            if width > 0 { x += width + 6 }
        }
        closeButton.frame = CGRect(x: w - 32, y: 7, width: 24, height: 24)
        divider.frame = CGRect(x: 0, y: 38, width: w, height: 1)
        // The list takes what it needs, at most a third.
        let room = max(0, bounds.height - 39)
        let listH = min(CGFloat(files.count) * Self.rowHeight + 8, max(Self.rowHeight + 8, (room / 3).rounded()))
        list.frame = CGRect(x: 0, y: 43, width: w, height: max(0, listH - 8))
        diffDivider.frame = CGRect(x: 0, y: 39 + listH, width: w, height: 1)
        viewer?.frame = CGRect(x: 0, y: 40 + listH, width: w, height: max(0, room - listH - 1))
        for child in children { child.layout() }
    }
}

private final class ChatFileRow: Widget {
    var onPress: () -> Void = {}
    var onOpen: () -> Void = {}
    var onUndo: () -> Void = {}
    var onContextMenu: (CGPoint) -> Void = { _ in }

    private let file: ChatFileChange
    private let isSelected: Bool
    private let background = RectangleWidget()
    private let icon: AssetIcon
    private let name: Label
    private let folder: Label
    private let counts: Label
    private let undo = AssetIcon(.glyph("rollback"), size: 14)
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }
    private var overUndo = false { didSet { if overUndo != oldValue { setNeedsLayout() } } }

    init(renderer: TextRenderer, file: ChatFileChange, isSelected: Bool) {
        self.file = file
        self.isSelected = isSelected
        let parts = file.path.split(separator: "/")
        let fileName = parts.last.map(String.init) ?? file.path
        icon = AssetIcon(.file(fileName), size: 16, fallbackSymbol: .file)
        name = Label(renderer, fileName, size: 12.5)
        folder = Label(renderer, parts.dropLast().joined(separator: "/"), size: 11, role: .muted)
        counts = Label(renderer, "", size: 11)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = file.path
        for w in [background, icon, name, folder, counts, undo] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    private var undoFrame: CGRect { CGRect(x: bounds.width - 34, y: 3, width: 24, height: max(0, bounds.height - 6)) }

    override var hoverHintText: String? {
        if overUndo { return L("Undo the changes in this file") }
        return file.movedFrom.map { L("Moved from \($0)") } ?? file.path
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme), h = bounds.height
        background.frame = CGRect(x: 6, y: 1, width: max(0, bounds.width - 12), height: h - 2)
        background.cornerRadius = 6
        background.color = isSelected ? palette.selectionActive : hovered ? palette.hover : .zero
        icon.frame = CGRect(x: 14, y: ((h - 16) / 2).rounded(), width: 16, height: 16)
        icon.layout()
        undo.color = overUndo ? palette.text : palette.textSecondary
        undo.frame = hovered ? CGRect(x: undoFrame.midX - 7, y: ((h - 14) / 2).rounded(), width: 14, height: 14) : .zero
        undo.layout()

        let word: (String, SIMD4<Float>)? = switch file.kind {
        case .added: (L("new"), palette.success)
        case .deleted: (L("deleted"), palette.danger)
        case .moved: (L("moved"), palette.info)
        case .edited: nil
        }
        var spans: [TextSpan] = word.map { [TextSpan($0.0, color: $0.1)] } ?? []
        if file.added > 0 { spans.append(TextSpan((spans.isEmpty ? "" : "  ") + "+\(file.added)", color: palette.success)) }
        if file.removed > 0 { spans.append(TextSpan((spans.isEmpty ? "" : "  ") + "−\(file.removed)", color: palette.danger)) }
        counts.spans = spans
        let countsW = ceil(counts.layoutSize(CGSize(width: 160, height: h)).width) + 1
        let right = hovered ? bounds.width - 38 : bounds.width - 14 - countsW
        counts.frame = hovered ? .zero : CGRect(x: right, y: 0, width: countsW, height: h)
        counts.layout()

        let nameText = file.path.split(separator: "/").last.map(String.init) ?? file.path
        name.setString(nameText, truncatingTo: max(0, right - 46))
        let nameW = min(name.layoutSize(CGSize(width: 1000, height: h)).width, max(0, right - 46))
        name.frame = CGRect(x: 38, y: 0, width: nameW, height: h)
        name.layout()
        let folderW = right - 8 - name.frame.maxX - 6
        folder.frame = folderW > 24 ? CGRect(x: name.frame.maxX + 6, y: 0, width: folderW, height: h) : .zero
        folder.setString(file.path.split(separator: "/").dropLast().joined(separator: "/"), truncatingTo: max(0, folderW))
        folder.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false; overUndo = false }
    override func hoverMoved(to localPoint: CGPoint) { overUndo = undoFrame.contains(localPoint) }

    override func pointerDown(_ event: PointerEvent) -> Bool {
        if event.button == .secondary {
            onContextMenu(CGPoint(x: absoluteFrame.minX + event.position.x, y: absoluteFrame.minY + event.position.y))
            return true
        }
        return super.pointerDown(event)
    }

    override func pointerUp(_ event: PointerEvent) -> Bool {
        guard event.button == .primary, bounds.contains(event.position) else { return true }
        if hovered, undoFrame.contains(event.position) { onUndo() } else if event.clickCount > 1 { onOpen() } else { onPress() }
        return true
    }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
}
