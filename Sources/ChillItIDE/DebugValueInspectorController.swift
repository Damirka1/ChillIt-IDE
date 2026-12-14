import AlloyApp
import ChillItCore
import Foundation

/// Manages debugger hover value popups (350 ms delay, lazy DAP tree expansion,
/// paged collection loading) and resizable, pinnable floating inspector windows.
@MainActor
final class DebugValueInspectorController {
    var onAddWatch: ((String) -> Void)?
    var onCopyToClipboard: ((String) -> Void)?
    var onPresentContextMenu: ((_ items: [DropdownMenuOverlay.Item], _ at: CGPoint) -> Void)?
    var onRefreshVariables: (() -> Void)?

    private let renderer: TextRenderer
    private weak var hostRoot: Widget?
    private weak var debugController: DebugController?

    // Hover debounce state
    private var pendingHover: (expression: String, point: CGPoint, fireAt: Date)?
    private var activeHoverExpression: String?
    private var activePopup: DebugValuePopupWidget?
    /// Leaving the expression closes the popup only after a short grace period, so the
    /// pointer can travel to it across neighbouring code.
    private var dismissAt: Date?
    /// Once the pointer has been inside, the popup stays until Esc, a click outside or a step.
    private var popupIsSticky = false
    private static let dismissGrace: TimeInterval = 0.3
    private var floatingWindows: [DebugValueFloatingWindow] = []

    var hasActivePopup: Bool { activePopup != nil }
    /// Hover and dismissal timers need frames while the pointer rests.
    var needsTick: Bool { pendingHover != nil || dismissAt != nil }

    init(renderer: TextRenderer, hostRoot: Widget, debugController: DebugController) {
        self.renderer = renderer
        self.hostRoot = hostRoot
        self.debugController = debugController
    }

    /// Called from `editor.onCodeHover` when hovering over source text.
    func handleCodeHover(
        info: (line: Int, column: Int, rootPoint: CGPoint)?,
        lines: [String],
        language: SourceLanguage
    ) {
        guard let debugController, debugController.stoppedThread != nil else {
            pendingHover = nil
            dismissPopup()
            return
        }
        if let popup = activePopup {
            if popup.isPointerInside { popupIsSticky = true }
            if popupIsSticky {
                pendingHover = nil
                dismissAt = nil
                return
            }
            if let info, popup.corridorContains(info.rootPoint) {
                pendingHover = nil
                dismissAt = nil
                return
            }
        }
        guard let info, lines.indices.contains(info.line),
              let expr = DebugValueInspector.expression(in: lines[info.line], at: info.column, language: language) else {
            pendingHover = nil
            scheduleDismiss()
            return
        }
        if expr == activeHoverExpression, activePopup != nil {
            pendingHover = nil
            dismissAt = nil
            return
        }
        if activePopup != nil { scheduleDismiss() }
        if pendingHover?.expression == expr {
            return
        }
        pendingHover = (expr, info.rootPoint, Date().addingTimeInterval(0.35))
    }

    /// Called every frame from `WorkspaceWindow.update()`.
    func tick() {
        if let popup = activePopup, popup.isPointerInside {
            popupIsSticky = true
            dismissAt = nil
        }
        if let deadline = dismissAt, Date() >= deadline {
            dismissAt = nil
            if !popupIsSticky { dismissPopup() }
        }
        guard let pending = pendingHover else { return }
        guard Date() >= pending.fireAt else { return }
        pendingHover = nil
        inspectExpression(pending.expression, at: pending.point)
    }

    /// Opens the hover value popup immediately (e.g. on clicking an inline debug value).
    func inspectExpression(_ expression: String, at rootPoint: CGPoint) {
        guard let debugController, debugController.stoppedThread != nil else { return }
        activeHoverExpression = expression
        debugController.evaluateDetailed(expression, context: "hover") { [weak self] result in
            guard let self, self.activeHoverExpression == expression else { return }
            switch result {
            case .success(let eval):
                self.presentPopup(variable: eval.asVariable, rootExpression: expression, near: rootPoint)
            case .failure:
                // Fallback: look up among already-loaded frame variables.
                if let match = debugController.lastFrameVariables.first(where: { $0.name == expression }) {
                    self.presentPopup(variable: match, rootExpression: expression, near: rootPoint)
                }
            }
        }
    }

    func dismissPopup() {
        activePopup?.removeFromParent()
        activePopup = nil
        activeHoverExpression = nil
        pendingHover = nil
        dismissAt = nil
        popupIsSticky = false
    }

    private func scheduleDismiss() {
        guard activePopup != nil, !popupIsSticky, dismissAt == nil else { return }
        dismissAt = Date().addingTimeInterval(Self.dismissGrace)
    }

    /// Closes the hover popup when clicking outside of it.
    func handleGlobalPointerDown(at rootPoint: CGPoint) {
        guard let popup = activePopup else { return }
        if !popup.cardFrame.contains(rootPoint) {
            dismissPopup()
        }
    }

    func onContinued() {
        dismissPopup()
        // Remove unpinned floating windows on resume/step; pinned windows survive and refresh on next stop.
        floatingWindows.removeAll { win in
            if !win.isPinned {
                win.removeFromParent()
                return true
            }
            return false
        }
    }

    func onStopped() {
        guard let debugController else { return }
        for win in floatingWindows where win.isPinned {
            win.refreshValue(using: debugController)
        }
    }

    func onEnded() {
        dismissPopup()
        for win in floatingWindows { win.removeFromParent() }
        floatingWindows.removeAll()
    }

    private func presentPopup(variable: DebugVariable, rootExpression: String, near rootPoint: CGPoint) {
        guard let hostRoot, let debugController else { return }
        dismissPopup()
        activeHoverExpression = rootExpression

        let popup = DebugValuePopupWidget(
            renderer: renderer,
            variable: variable,
            rootExpression: rootExpression,
            anchor: rootPoint,
            controller: debugController,
            onPopOut: { [weak self] currentVar, expr, frame in
                self?.dismissPopup()
                self?.openFloatingWindow(variable: currentVar, rootExpression: expr, initialFrame: frame)
            },
            onClose: { [weak self] in self?.dismissPopup() },
            onAddWatch: { [weak self] expr in self?.onAddWatch?(expr) },
            onCopy: { [weak self] text in self?.onCopyToClipboard?(text) },
            onContextMenu: { [weak self] items, pt in self?.onPresentContextMenu?(items, pt) },
            onValueEdited: { [weak self] in self?.onRefreshVariables?() }
        )
        activePopup = popup
        hostRoot.addChild(popup)
        hostRoot.setNeedsLayout()
    }

    private func openFloatingWindow(variable: DebugVariable, rootExpression: String, initialFrame: CGRect) {
        guard let hostRoot, let debugController else { return }
        let offset = CGFloat(floatingWindows.count % 6) * 24
        let startRect = CGRect(
            x: max(20, initialFrame.minX + offset),
            y: max(40, initialFrame.minY + offset),
            width: max(380, initialFrame.width),
            height: max(280, initialFrame.height)
        )
        let win = DebugValueFloatingWindow(
            renderer: renderer,
            variable: variable,
            rootExpression: rootExpression,
            initialFrame: startRect,
            controller: debugController,
            onClose: { [weak self] window in
                window.removeFromParent()
                self?.floatingWindows.removeAll { $0 === window }
            },
            onAddWatch: { [weak self] expr in self?.onAddWatch?(expr) },
            onCopy: { [weak self] text in self?.onCopyToClipboard?(text) },
            onContextMenu: { [weak self] items, pt in self?.onPresentContextMenu?(items, pt) },
            onValueEdited: { [weak self] in self?.onRefreshVariables?() }
        )
        floatingWindows.append(win)
        hostRoot.addChild(win)
        hostRoot.setNeedsLayout()
    }
}

// MARK: - Shared Inspector Body (Tree / Text / JSON / Hex-Bin + Paging + Context Menu + Set Value)

private final class DebugValueInspectorBody: Widget, @unchecked Sendable {
    private static let pageSize = 50

    private struct NodeMeta {
        let variable: DebugVariable
        let expressionPath: String
        let parentReference: Int?
        let isLoadMore: Bool
        let loadMoreParentRef: Int?
        let loadMoreNextStart: Int
        let loadMoreTotal: Int
    }

    private let renderer: TextRenderer
    private weak var controller: DebugController?
    private let onAddWatch: (String) -> Void
    private let onCopy: (String) -> Void
    private let onContextMenu: ([DropdownMenuOverlay.Item], CGPoint) -> Void
    private let onValueEdited: () -> Void

    private(set) var rootVariable: DebugVariable
    let rootExpression: String
    private var previousSnapshot: [String: String] = [:]
    private var currentSnapshot: [String: String] = [:]

    private var childrenByRef: [Int: [DebugVariable]] = [:]
    private var loadedIndexedCountByRef: [Int: Int] = [:]
    private var totalIndexedByRef: [Int: Int] = [:]
    private var nodeMetaByID: [String: NodeMeta] = [:]
    private var refByNodeID: [String: Int] = [:]
    private var activeMode: DebugValueViewMode = .tree
    private var availableModes: [DebugValueViewMode] = [.tree, .text]

    /// Mode switch shown in the owner's header.
    let modeTabs = DebugModeTabs()
    /// Called when the number of visible rows changes, so a popup can resize to its content.
    var onContentChange: (() -> Void)?
    private let tree: TreeViewWidget
    private let textViewer: CodeEditorWidget
    private let editBar = Widget()
    private let editBarBackground = RectangleWidget()
    private let editField: TextField
    private let editCancelBtn: IconButton
    private var editingMeta: NodeMeta?

    init(
        renderer: TextRenderer,
        variable: DebugVariable,
        rootExpression: String,
        controller: DebugController,
        onAddWatch: @escaping (String) -> Void,
        onCopy: @escaping (String) -> Void,
        onContextMenu: @escaping ([DropdownMenuOverlay.Item], CGPoint) -> Void,
        onValueEdited: @escaping () -> Void
    ) {
        self.renderer = renderer
        self.rootVariable = variable
        self.rootExpression = rootExpression
        self.controller = controller
        self.onAddWatch = onAddWatch
        self.onCopy = onCopy
        self.onContextMenu = onContextMenu
        self.onValueEdited = onValueEdited

        let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
        self.tree = TreeViewWidget(textRenderer: mono, rowHeight: 22)
        self.textViewer = CodeEditorWidget(textRenderer: mono, text: "")
        self.editField = TextField(textRenderer: mono, placeholder: "New value…")
        self.editCancelBtn = IconButton(.close, side: 20, iconSize: 10, accessibility: "Cancel") {}
        super.init()

        tree.indentPerLevel = 14
        tree.fontSize = 12
        modeTabs.onSelect = { [weak self] mode in self?.selectMode(mode) }
        textViewer.isEditable = false
        textViewer.showsLineNumbers = false
        textViewer.gutterWidth = 8
        textViewer.wrapsLines = true
        textViewer.highlightsCurrentLine = false

        addChild(tree)
        addChild(textViewer)
        addChild(editBar)
        editBarBackground.isHitTestVisible = false
        editBar.addChild(editBarBackground)
        editBar.addChild(editField)
        editBar.addChild(editCancelBtn)

        editCancelBtn.onPress = { [weak self] in self?.cancelEdit() }
        editField.onSubmit = { [weak self] newVal in self?.commitEdit(newVal) }

        tree.onExpansionChange = { [weak self] id, expanded in
            self?.onContentChange?()
            guard let self, expanded, let key = id.base as? String else { return }
            guard let ref = self.refByNodeID[key], ref > 0, self.childrenByRef[ref] == nil else { return }
            let meta = self.nodeMetaByID[key]
            self.loadChildren(forReference: ref, indexedTotal: meta?.variable.indexedVariables, namedTotal: meta?.variable.namedVariables)
        }

        tree.onActivate = { [weak self] id in
            guard let self, let key = id.base as? String, let meta = self.nodeMetaByID[key] else { return }
            if meta.isLoadMore, let parentRef = meta.loadMoreParentRef {
                self.loadMoreIndexed(forReference: parentRef, start: meta.loadMoreNextStart, total: meta.loadMoreTotal)
            }
        }

        tree.onSelect = { [weak self] id in
            guard let self, let key = id.base as? String, let meta = self.nodeMetaByID[key] else { return }
            if meta.isLoadMore, let parentRef = meta.loadMoreParentRef {
                self.loadMoreIndexed(forReference: parentRef, start: meta.loadMoreNextStart, total: meta.loadMoreTotal)
            }
        }

        tree.onContextMenu = { [weak self] id, rootPoint in
            guard let self, let key = id?.base as? String, let meta = self.nodeMetaByID[key], !meta.isLoadMore else { return }
            self.showNodeContextMenu(for: meta, at: rootPoint)
        }

        currentSnapshot[rootExpression] = variable.value
        rebuildModes()
        rebuildTree()
        // Auto-expand root when it has children so inspecting an object shows its fields immediately.
        if variable.reference > 0 {
            let rootKey = "root"
            tree.expandedIDs.insert(AnyHashable(rootKey))
            loadChildren(forReference: variable.reference, indexedTotal: variable.indexedVariables, namedTotal: variable.namedVariables)
        }
    }

    func updateRoot(_ newVariable: DebugVariable) {
        previousSnapshot = currentSnapshot
        currentSnapshot = [rootExpression: newVariable.value]
        rootVariable = newVariable
        childrenByRef.removeAll()
        loadedIndexedCountByRef.removeAll()
        totalIndexedByRef.removeAll()
        rebuildModes()
        rebuildTree()
        refreshTextViewer()
        if newVariable.reference > 0 {
            let rootKey = "root"
            tree.expandedIDs.insert(AnyHashable(rootKey))
            loadChildren(forReference: newVariable.reference, indexedTotal: newVariable.indexedVariables, namedTotal: newVariable.namedVariables)
        }
    }

    private func rebuildModes() {
        let modes = DebugValueInspector.availableModes(
            value: rootVariable.value,
            type: rootVariable.type,
            hasChildren: rootVariable.reference > 0
        )
        availableModes = modes
        if !modes.contains(activeMode) { activeMode = .tree }
        modeTabs.setModes(modes, selected: activeMode)
        setNeedsLayout()
    }

    private func selectMode(_ mode: DebugValueViewMode) {
        activeMode = mode
        modeTabs.setModes(availableModes, selected: mode)
        refreshTextViewer()
        setNeedsLayout()
    }

    private func refreshTextViewer() {
        switch activeMode {
        case .tree:
            break
        case .text:
            textViewer.highlighter = ChillHighlighter.make(for: .plainText)
            textViewer.text = DebugValueInspector.unquoteString(rootVariable.value)
        case .json:
            textViewer.highlighter = ChillHighlighter.make(for: .json)
            textViewer.text = DebugValueInspector.prettyJSON(rootVariable.value) ?? rootVariable.value
        case .number:
            textViewer.highlighter = ChillHighlighter.make(for: .plainText)
            if let num = DebugValueInspector.parseInteger(rootVariable.value) {
                textViewer.text = DebugValueInspector.formatIntegerBases(num)
            } else {
                textViewer.text = rootVariable.value
            }
        }
    }

    private func loadChildren(forReference ref: Int, indexedTotal: Int?, namedTotal: Int?) {
        guard let controller else { return }
        if let total = indexedTotal, total > Self.pageSize {
            totalIndexedByRef[ref] = total
            MainActor.assumeIsolated {
                controller.loadChildrenSlice(of: ref, filter: "indexed", start: 0, count: Self.pageSize) { [weak self] indexedItems in
                    guard let self else { return }
                    if indexedItems.isEmpty {
                        controller.loadChildrenSlice(of: ref, filter: nil, start: 0, count: Self.pageSize) { [weak self] fallbackItems in
                            guard let self else { return }
                            self.loadedIndexedCountByRef[ref] = fallbackItems.count
                            self.childrenByRef[ref] = fallbackItems
                            self.rebuildTree()
                        }
                        return
                    }
                    self.loadedIndexedCountByRef[ref] = indexedItems.count
                    if (namedTotal ?? 0) > 0 {
                        controller.loadChildrenSlice(of: ref, filter: "named", start: nil, count: nil) { [weak self] namedItems in
                            guard let self else { return }
                            self.childrenByRef[ref] = namedItems + indexedItems
                            self.rebuildTree()
                        }
                    } else {
                        self.childrenByRef[ref] = indexedItems
                        self.rebuildTree()
                    }
                }
            }
        } else {
            MainActor.assumeIsolated {
                controller.loadChildrenSlice(of: ref, filter: nil, start: nil, count: nil) { [weak self] items in
                    guard let self else { return }
                    self.childrenByRef[ref] = items
                    self.rebuildTree()
                }
            }
        }
    }

    private func loadMoreIndexed(forReference ref: Int, start: Int, total: Int) {
        guard let controller else { return }
        let count = min(Self.pageSize, max(1, total - start))
        MainActor.assumeIsolated {
            controller.loadChildrenSlice(of: ref, filter: "indexed", start: start, count: count) { [weak self] more in
                guard let self else { return }
                var existing = self.childrenByRef[ref] ?? []
                existing.append(contentsOf: more)
                self.childrenByRef[ref] = existing
                self.loadedIndexedCountByRef[ref] = start + more.count
                self.rebuildTree()
            }
        }
    }

    private func rebuildTree() {
        nodeMetaByID.removeAll()
        refByNodeID.removeAll()
        let palette = ChillPalette.of(theme)
        let rootNode = makeNode(
            variable: rootVariable,
            nodeKey: "root",
            expressionPath: rootExpression,
            parentReference: nil,
            palette: palette
        )
        // An object opens straight onto its fields; the header already names it.
        if rootVariable.reference > 0 {
            if childrenByRef[rootVariable.reference] == nil {
                tree.nodes = [TreeViewWidget.Node(id: AnyHashable("loading"), title: "Loading…",
                                                  titleColor: palette.textMuted)]
            } else if rootNode.children.isEmpty {
                tree.nodes = [TreeViewWidget.Node(id: AnyHashable("empty"), title: "No members",
                                                  titleColor: palette.textMuted)]
            } else {
                tree.nodes = rootNode.children
            }
        } else {
            tree.nodes = [rootNode]
        }
        onContentChange?()
    }

    /// Rows the tree shows now, for sizing a popup to its content.
    var visibleRowCount: Int { tree.visibleRows.count }
    var isShowingTree: Bool { activeMode == .tree }
    /// Room the Set Value field takes below the content.
    var extraHeight: CGFloat { editingMeta != nil ? 32 : 0 }

    /// `name = value` with the value colored like source code; changed values use the accent.
    private func titleSpans(for variable: DebugVariable, changed: Bool, palette: ChillPalette) -> [TextSpan] {
        let shown = DebugValueInspector.displayValue(variable.value)
        var spans = [TextSpan(variable.name, color: palette.syntax[.field] ?? palette.text)]
        guard !shown.isEmpty else { return spans }
        let valueColor: SIMD4<Float>
        if changed {
            valueColor = palette.accent
        } else {
            switch DebugValueInspector.valueKind(variable.value) {
            case .string: valueColor = palette.syntax[.string] ?? palette.text
            case .number: valueColor = palette.syntax[.number] ?? palette.text
            case .keyword: valueColor = palette.syntax[.keyword] ?? palette.text
            case .object: valueColor = palette.textSecondary
            case .other: valueColor = palette.text
            }
        }
        spans.append(TextSpan(" = ", color: palette.textMuted))
        spans.append(TextSpan(shown, color: valueColor))
        return spans
    }

    private func makeNode(
        variable: DebugVariable,
        nodeKey: String,
        expressionPath: String,
        parentReference: Int?,
        palette: ChillPalette
    ) -> TreeViewWidget.Node {
        currentSnapshot[expressionPath] = variable.value
        let changed = previousSnapshot[expressionPath] != nil && previousSnapshot[expressionPath] != variable.value
        nodeMetaByID[nodeKey] = NodeMeta(
            variable: variable,
            expressionPath: expressionPath,
            parentReference: parentReference,
            isLoadMore: false,
            loadMoreParentRef: nil,
            loadMoreNextStart: 0,
            loadMoreTotal: 0
        )
        if variable.reference > 0 {
            refByNodeID[nodeKey] = variable.reference
        }

        let title = variable.value.isEmpty ? variable.name : "\(variable.name) = \(variable.value)"

        var childNodes: [TreeViewWidget.Node] = []
        if variable.reference > 0, let loaded = childrenByRef[variable.reference] {
            for (idx, child) in loaded.enumerated() {
                let childPath = DebugValueInspector.childExpression(parent: expressionPath, child: child)
                let childKey = "\(nodeKey)/\(idx):\(child.name)"
                childNodes.append(makeNode(
                    variable: child,
                    nodeKey: childKey,
                    expressionPath: childPath,
                    parentReference: variable.reference,
                    palette: palette
                ))
            }
            if let total = totalIndexedByRef[variable.reference],
               let loadedCount = loadedIndexedCountByRef[variable.reference],
               loadedCount < total {
                let moreKey = "\(nodeKey)/__more__\(loadedCount)"
                nodeMetaByID[moreKey] = NodeMeta(
                    variable: DebugVariable(name: "Load more", value: ""),
                    expressionPath: expressionPath,
                    parentReference: variable.reference,
                    isLoadMore: true,
                    loadMoreParentRef: variable.reference,
                    loadMoreNextStart: loadedCount,
                    loadMoreTotal: total
                )
                childNodes.append(TreeViewWidget.Node(
                    id: AnyHashable(moreKey),
                    title: "Load more… (\(loadedCount) / \(total))",
                    titleColor: palette.accent,
                    isExpandable: false
                ))
            }
        }

        return TreeViewWidget.Node(
            id: AnyHashable(nodeKey),
            title: title,
            isExpandable: variable.reference > 0,
            isExpandedByDefault: false,
            children: childNodes,
            titleSpans: titleSpans(for: variable, changed: changed, palette: palette),
            trailingText: variable.type.map(DebugValueInspector.shortTypeName)
        )
    }

    private func showNodeContextMenu(for meta: NodeMeta, at rootPoint: CGPoint) {
        let caps = MainActor.assumeIsolated { controller?.capabilities ?? DebugCapabilities() }
        let canSet = (meta.parentReference != nil && caps.supportsSetVariable) || caps.supportsSetExpression
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .file, title: "Copy Value") { [weak self] in
                self?.onCopy(meta.variable.value)
            },
            .action(icon: .code, title: "Copy Expression (\(meta.expressionPath))") { [weak self] in
                self?.onCopy(meta.expressionPath)
            },
            .action(icon: .plus, title: "Add to Watches") { [weak self] in
                self?.onAddWatch(meta.expressionPath)
            }
        ]
        if canSet {
            items.append(.separator)
            items.append(.action(icon: .pencil, title: "Set Value…") { [weak self] in
                self?.beginEdit(meta)
            })
        }
        onContextMenu(items, rootPoint)
    }

    private func beginEdit(_ meta: NodeMeta) {
        editingMeta = meta
        editField.text = meta.variable.value
        setNeedsLayout()
        resolvedInputHandler?.becomeFirstResponder(editField)
    }

    private func cancelEdit() {
        editingMeta = nil
        setNeedsLayout()
    }

    private func commitEdit(_ newValue: String) {
        guard let meta = editingMeta, let controller else { return }
        let caps = MainActor.assumeIsolated { controller.capabilities }
        editingMeta = nil
        setNeedsLayout()

        let finish: @MainActor @Sendable (Result<String, any Error>) -> Void = { [weak self] result in
            guard let self else { return }
            if case .success = result {
                self.onValueEdited()
                controller.evaluateDetailed(self.rootExpression, context: "watch") { [weak self] eval in
                    if case .success(let updated) = eval {
                        self?.updateRoot(updated.asVariable)
                    }
                }
            }
        }

        MainActor.assumeIsolated {
            if let parentRef = meta.parentReference, caps.supportsSetVariable {
                controller.setVariable(parentReference: parentRef, name: meta.variable.name, value: newValue, completion: finish)
            } else if caps.supportsSetExpression {
                controller.setExpression(meta.expressionPath, value: newValue, completion: finish)
            }
        }
    }

    override func layoutSubviews() {
        let editH: CGFloat = editingMeta != nil ? 32 : 0
        let contentFrame = CGRect(x: 4, y: 4, width: max(0, bounds.width - 8),
                                  height: max(0, bounds.height - editH - 8))
        if activeMode == .tree {
            tree.frame = contentFrame
            tree.layout()
            textViewer.frame = .zero
        } else {
            tree.frame = .zero
            textViewer.frame = contentFrame
            textViewer.layout()
        }

        if editingMeta != nil {
            editBar.frame = CGRect(x: 6, y: bounds.height - editH - 2, width: max(0, bounds.width - 12), height: editH - 4)
            editBarBackground.frame = editBar.bounds
            editBarBackground.cornerRadius = 6
            editBarBackground.color = theme.controlFill
            editField.frame = CGRect(x: 4, y: 2, width: max(40, editBar.bounds.width - 32), height: 24)
            editField.layout()
            editCancelBtn.frame = CGRect(x: editBar.bounds.width - 24, y: 4, width: 20, height: 20)
            editCancelBtn.layout()
        } else {
            editBar.frame = .zero
        }
    }
}

/// Compact segmented switch between Tree / Text / JSON / Hex views.
final class DebugModeTabs: Widget {
    var onSelect: (DebugValueViewMode) -> Void = { _ in }
    private var tabs: [(mode: DebugValueViewMode, tab: DebugModeTab)] = []

    func setModes(_ modes: [DebugValueViewMode], selected: DebugValueViewMode) {
        if tabs.map(\.mode) != modes {
            for item in tabs { item.tab.removeFromParent() }
            tabs = modes.map { mode in
                let tab = DebugModeTab(title: mode.rawValue)
                tab.onPress = { [weak self] in self?.onSelect(mode) }
                addChild(tab)
                return (mode, tab)
            }
        }
        for item in tabs { item.tab.isSelected = item.mode == selected }
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let width = tabs.reduce(CGFloat(0)) { $0 + $1.tab.preferredWidth } + CGFloat(max(0, tabs.count - 1)) * 2
        return CGSize(width: width, height: 22)
    }

    override func layoutSubviews() {
        var x: CGFloat = 0
        for item in tabs {
            let width = item.tab.preferredWidth
            item.tab.frame = CGRect(x: x, y: ((bounds.height - 22) / 2).rounded(), width: width, height: 22)
            item.tab.layout()
            x += width + 2
        }
    }
}

private final class DebugModeTab: Widget {
    var onPress: () -> Void = {}
    var isSelected = false { didSet { if isSelected != oldValue { setNeedsLayout() } } }
    private let background = RectangleWidget()
    private let label: TextWidget
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }

    init(title: String) {
        label = TextWidget(textRenderer: FontRegistry.shared.renderer(for: .custom("semibold")) ?? TextRenderer.current!)
        super.init()
        cursor = .pointingHand
        label.string = title
        label.fontSize = 11
        label.isHitTestVisible = false
        background.isHitTestVisible = false
        addChild(background)
        addChild(label)
    }

    var preferredWidth: CGFloat {
        label.layoutSize(CGSize(width: 200, height: 22)).width + 16
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 5
        if isSelected {
            background.color = SIMD4(palette.accent.x, palette.accent.y, palette.accent.z, 0.14)
        } else if hovered {
            background.color = palette.hover
        } else {
            background.color = .zero
        }
        label.color = isSelected ? palette.accent : palette.textSecondary
        let size = label.layoutSize(bounds.size)
        label.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: 0, width: size.width, height: bounds.height)
        label.layout()
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}

// MARK: - Card chrome shared by the popup and floating windows

/// Shadow, border, fill and header divider of an inspector card. Purely decorative and never
/// hit-tested: interactive widgets are the card owner's own children, drawn above these layers.
private final class DebugInspectorChrome {
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let fill = RectangleWidget()
    private let divider = RectangleWidget()

    func install(in owner: Widget) {
        for layer in [shadow, border, fill, divider] as [Widget] {
            layer.isHitTestVisible = false
            owner.addChild(layer)
        }
    }

    func layout(card: CGRect, headerHeight: CGFloat, highlighted: Bool, theme: WidgetTheme) {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        shadow.frame = card
        shadow.cornerRadius = 8
        shadow.blurRadius = 18
        shadow.offsetY = 6
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.42 : 0.16)
        border.frame = card
        border.cornerRadius = 8
        border.color = highlighted ? palette.accent : palette.border
        fill.frame = card.insetBy(dx: 1, dy: 1)
        fill.cornerRadius = 7
        fill.color = palette.overlay
        divider.frame = CGRect(x: card.minX + 1, y: card.minY + headerHeight, width: max(0, card.width - 2), height: 1)
        divider.color = palette.border
    }
}

/// `expression  Type` in the card header.
private func makeInspectorTitle(_ renderer: TextRenderer) -> TextWidget {
    let title = TextWidget(textRenderer: FontRegistry.shared.renderer(for: .mono) ?? renderer)
    title.fontSize = 12
    title.isHitTestVisible = false
    return title
}

private func inspectorTitleSpans(expression: String, type: String?, theme: WidgetTheme) -> [TextSpan] {
    let palette = ChillPalette.of(theme)
    var spans = [TextSpan(expression, color: palette.textHeading)]
    if let type, !type.isEmpty {
        spans.append(TextSpan("  " + DebugValueInspector.shortTypeName(type), color: palette.textMuted))
    }
    return spans
}

// MARK: - Hover Popup Widget

private final class DebugValuePopupWidget: Widget {
    private static let headerHeight: CGFloat = 32
    /// Tree row pitch: 22 pt rows plus the list's 1 pt spacing.
    private static let rowHeight: CGFloat = 23

    private let chrome = DebugInspectorChrome()
    private let titleLabel: TextWidget
    private let pinBtn: IconButton
    private let closeBtn: IconButton
    private let body: DebugValueInspectorBody
    private let anchor: CGPoint
    private let rootExpression: String
    private(set) var isPointerInside = false
    private(set) var cardFrame: CGRect = .zero

    init(
        renderer: TextRenderer,
        variable: DebugVariable,
        rootExpression: String,
        anchor: CGPoint,
        controller: DebugController,
        onPopOut: @escaping (DebugVariable, String, CGRect) -> Void,
        onClose: @escaping () -> Void,
        onAddWatch: @escaping (String) -> Void,
        onCopy: @escaping (String) -> Void,
        onContextMenu: @escaping ([DropdownMenuOverlay.Item], CGPoint) -> Void,
        onValueEdited: @escaping () -> Void
    ) {
        self.anchor = anchor
        self.rootExpression = rootExpression
        self.titleLabel = makeInspectorTitle(renderer)
        self.body = DebugValueInspectorBody(
            renderer: renderer,
            variable: variable,
            rootExpression: rootExpression,
            controller: controller,
            onAddWatch: onAddWatch,
            onCopy: onCopy,
            onContextMenu: onContextMenu,
            onValueEdited: onValueEdited
        )
        self.pinBtn = IconButton(.plus, glyph: "pin", side: 22, iconSize: 14, accessibility: "Pin in a Window") {}
        self.closeBtn = IconButton(.close, side: 22, iconSize: 12, accessibility: "Close") {}
        super.init()

        chrome.install(in: self)
        addChild(titleLabel)
        addChild(body.modeTabs)
        addChild(pinBtn)
        addChild(closeBtn)
        addChild(body)

        body.onContentChange = { [weak self] in self?.setNeedsLayout() }
        pinBtn.onPress = { [weak self] in
            guard let self else { return }
            onPopOut(self.body.rootVariable, rootExpression, self.cardFrame)
        }
        closeBtn.onPress = onClose
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { isPointerInside = true }
    override func hoverEnded() { isPointerInside = false }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func hitTest(_ point: CGPoint) -> Widget? {
        guard cardFrame.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }

    /// The card plus the band between the hovered line and the card, widened a little
    /// so a diagonal path toward the card does not count as leaving.
    func corridorContains(_ rootPoint: CGPoint) -> Bool {
        guard cardFrame != .zero else { return false }
        let origin = absoluteFrame.origin
        let point = CGPoint(x: rootPoint.x - origin.x, y: rootPoint.y - origin.y)
        let left = min(anchor.x, cardFrame.minX) - 24
        let right = max(anchor.x, cardFrame.maxX) + 24
        // Starts past the hovered line, so other expressions on that line still open their own popup.
        let isBelow = cardFrame.minY >= anchor.y
        let top = isBelow ? anchor.y + 6 : cardFrame.minY
        let bottom = isBelow ? cardFrame.maxY : anchor.y - 6
        return CGRect(x: left, y: top, width: right - left, height: bottom - top).contains(point)
    }

    override func layoutSubviews() {
        let headerH = Self.headerHeight
        let w: CGFloat = min(480, max(300, bounds.width - 24))
        // Fit the rows that are open now; long lists scroll inside.
        let rows = CGFloat(max(1, body.visibleRowCount))
        let contentH = body.isShowingTree ? rows * Self.rowHeight + 10 : 220
        let h = min(360, max(64, headerH + 1 + contentH + body.extraHeight))
        let x = max(8, min(anchor.x - 16, bounds.width - w - 8))
        // Just under the hovered line, so reaching the card crosses as little code as possible.
        let belowY = anchor.y + 12
        let y = (belowY + h <= bounds.height - 8) ? belowY : max(8, anchor.y - h - 12)
        cardFrame = CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
        chrome.layout(card: cardFrame, headerHeight: headerH, highlighted: false, theme: theme)

        let c = cardFrame
        closeBtn.frame = CGRect(x: c.maxX - 28, y: c.minY + 5, width: 22, height: 22)
        closeBtn.layout()
        pinBtn.frame = CGRect(x: c.maxX - 52, y: c.minY + 5, width: 22, height: 22)
        pinBtn.layout()
        let tabsW = body.modeTabs.sizeThatFits(.zero).width
        body.modeTabs.frame = CGRect(x: c.maxX - 60 - tabsW, y: c.minY + 5, width: tabsW, height: 22)
        body.modeTabs.layout()
        titleLabel.spans = inspectorTitleSpans(expression: rootExpression, type: body.rootVariable.type, theme: theme)
        titleLabel.frame = CGRect(x: c.minX + 12, y: c.minY, width: max(40, c.width - tabsW - 84), height: headerH)
        titleLabel.layout()
        body.frame = CGRect(x: c.minX + 1, y: c.minY + headerH + 1, width: c.width - 2, height: max(0, c.height - headerH - 2))
        body.layout()
    }
}

// MARK: - Resizable, Pinnable Floating Window

private final class DebugValueFloatingWindow: Widget {
    private static let headerHeight: CGFloat = 34

    private let chrome = DebugInspectorChrome()
    private let titleLabel: TextWidget
    private let pinBtn: IconButton
    private let closeBtn: IconButton
    private let gripH = RectangleWidget()
    private let gripV = RectangleWidget()
    private let body: DebugValueInspectorBody
    private let rootExpression: String

    private(set) var isPinned = true { didSet { pinBtn.isOn = isPinned; setNeedsLayout() } }
    private var windowFrame: CGRect
    private var dragMode: DragMode?

    private enum DragMode {
        case move(startOffset: CGPoint)
        case resize(startPoint: CGPoint, startSize: CGSize)
    }

    init(
        renderer: TextRenderer,
        variable: DebugVariable,
        rootExpression: String,
        initialFrame: CGRect,
        controller: DebugController,
        onClose: @escaping (DebugValueFloatingWindow) -> Void,
        onAddWatch: @escaping (String) -> Void,
        onCopy: @escaping (String) -> Void,
        onContextMenu: @escaping ([DropdownMenuOverlay.Item], CGPoint) -> Void,
        onValueEdited: @escaping () -> Void
    ) {
        self.windowFrame = initialFrame
        self.rootExpression = rootExpression
        self.titleLabel = makeInspectorTitle(renderer)
        self.body = DebugValueInspectorBody(
            renderer: renderer,
            variable: variable,
            rootExpression: rootExpression,
            controller: controller,
            onAddWatch: onAddWatch,
            onCopy: onCopy,
            onContextMenu: onContextMenu,
            onValueEdited: onValueEdited
        )
        self.pinBtn = IconButton(.plus, glyph: "pin", side: 24, iconSize: 14, accessibility: "Keep After Stepping") {}
        self.closeBtn = IconButton(.close, side: 24, iconSize: 12, accessibility: "Close Window") {}
        super.init()

        chrome.install(in: self)
        for grip in [gripH, gripV] {
            grip.isHitTestVisible = false
            addChild(grip)
        }
        addChild(titleLabel)
        addChild(body.modeTabs)
        addChild(pinBtn)
        addChild(closeBtn)
        addChild(body)
        pinBtn.isOn = true

        pinBtn.onPress = { [weak self] in self?.isPinned.toggle() }
        closeBtn.onPress = { [weak self] in
            guard let self else { return }
            onClose(self)
        }
    }

    @MainActor
    func refreshValue(using controller: DebugController) {
        controller.evaluateDetailed(body.rootExpression, context: "watch") { [weak self] result in
            guard let self else { return }
            if case .success(let eval) = result {
                self.body.updateRoot(eval.asVariable)
            }
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func hitTest(_ point: CGPoint) -> Widget? {
        guard windowFrame.contains(point) else { return nil }
        // Header and resize corner belong to the window itself; buttons in the header win first.
        if let hit = super.hitTest(point), hit !== self { return hit }
        return self
    }

    private func isResizeCorner(_ local: CGPoint) -> Bool {
        local.x >= windowFrame.maxX - 16 && local.y >= windowFrame.maxY - 16
    }

    private func isHeader(_ local: CGPoint) -> Bool {
        local.y <= windowFrame.minY + Self.headerHeight
    }

    override func cursor(at localPoint: CGPoint) -> UICursor? {
        if isResizeCorner(localPoint) { return .resizeHorizontal }
        if isHeader(localPoint) { return dragMode == nil ? .grab : .grabbing }
        return nil
    }

    override func pointerDown(_ event: PointerEvent) -> Bool {
        guard event.button == .primary else { return false }
        if isResizeCorner(event.position) {
            dragMode = .resize(startPoint: event.position, startSize: windowFrame.size)
            return true
        }
        if isHeader(event.position) {
            dragMode = .move(startOffset: CGPoint(x: event.position.x - windowFrame.minX,
                                                  y: event.position.y - windowFrame.minY))
            return true
        }
        return false
    }

    override func pointerMoved(_ event: PointerEvent) -> Bool {
        guard let mode = dragMode else { return false }
        switch mode {
        case .move(let offset):
            let nx = max(0, min(bounds.width - windowFrame.width, event.position.x - offset.x))
            let ny = max(0, min(bounds.height - windowFrame.height, event.position.y - offset.y))
            windowFrame.origin = CGPoint(x: nx.rounded(), y: ny.rounded())
        case .resize(let startPt, let startSize):
            let nw = max(300, min(bounds.width - windowFrame.minX, startSize.width + (event.position.x - startPt.x)))
            let nh = max(160, min(bounds.height - windowFrame.minY, startSize.height + (event.position.y - startPt.y)))
            windowFrame.size = CGSize(width: nw.rounded(), height: nh.rounded())
        }
        setNeedsLayout()
        return true
    }

    override func pointerUp(_ event: PointerEvent) -> Bool {
        guard dragMode != nil else { return false }
        dragMode = nil
        return true
    }

    override func layoutSubviews() {
        let clampedX = max(4, min(windowFrame.minX, max(4, bounds.width - windowFrame.width - 4)))
        let clampedY = max(4, min(windowFrame.minY, max(4, bounds.height - windowFrame.height - 4)))
        windowFrame.origin = CGPoint(x: clampedX, y: clampedY)
        let c = windowFrame
        let headerH = Self.headerHeight
        chrome.layout(card: c, headerHeight: headerH, highlighted: isPinned, theme: theme)

        closeBtn.frame = CGRect(x: c.maxX - 30, y: c.minY + 5, width: 24, height: 24)
        closeBtn.layout()
        pinBtn.frame = CGRect(x: c.maxX - 56, y: c.minY + 5, width: 24, height: 24)
        pinBtn.layout()
        let tabsW = body.modeTabs.sizeThatFits(.zero).width
        body.modeTabs.frame = CGRect(x: c.maxX - 64 - tabsW, y: c.minY + 6, width: tabsW, height: 22)
        body.modeTabs.layout()
        titleLabel.spans = inspectorTitleSpans(expression: rootExpression, type: body.rootVariable.type, theme: theme)
        titleLabel.frame = CGRect(x: c.minX + 12, y: c.minY, width: max(40, c.width - tabsW - 90), height: headerH)
        titleLabel.layout()

        body.frame = CGRect(x: c.minX + 1, y: c.minY + headerH + 1, width: c.width - 2, height: max(0, c.height - headerH - 10))
        body.layout()

        // Two short bars forming the resize corner.
        let grip = ChillPalette.of(theme).textMuted
        gripH.frame = CGRect(x: c.maxX - 12, y: c.maxY - 5, width: 8, height: 1.5)
        gripV.frame = CGRect(x: c.maxX - 5, y: c.maxY - 12, width: 1.5, height: 8)
        gripH.color = grip
        gripV.color = grip
    }
}
