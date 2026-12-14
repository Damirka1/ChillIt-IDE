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

    private var modeButtons: [(mode: DebugValueViewMode, btn: ButtonWidget)] = []
    private let tree: TreeViewWidget
    private let textViewer: CodeEditorWidget
    private let editBar = Surface(.panel)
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

        tree.indentPerLevel = 16
        textViewer.isEditable = false
        textViewer.showsLineNumbers = false
        textViewer.gutterWidth = 8
        textViewer.wrapsLines = true
        textViewer.highlightsCurrentLine = false

        addChild(tree)
        addChild(textViewer)
        addChild(editBar)
        editBar.addChild(editField)
        editBar.addChild(editCancelBtn)

        editCancelBtn.onPress = { [weak self] in self?.cancelEdit() }
        editField.onSubmit = { [weak self] newVal in self?.commitEdit(newVal) }

        tree.onExpansionChange = { [weak self] id, expanded in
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
        for pair in modeButtons { pair.btn.removeFromParent() }
        modeButtons.removeAll()
        for mode in modes {
            let btn = ButtonWidget(textRenderer: renderer)
            btn.label = mode.rawValue
            btn.fontSize = 11
            btn.onPress = { [weak self] in
                self?.selectMode(mode)
            }
            addChild(btn)
            modeButtons.append((mode, btn))
        }
        setNeedsLayout()
    }

    private func selectMode(_ mode: DebugValueViewMode) {
        activeMode = mode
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
        tree.nodes = [rootNode]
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

        let typed = variable.type.map { "\(variable.name): \($0)" } ?? variable.name
        let title = variable.value.isEmpty ? typed : "\(typed) = \(variable.value)"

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
            titleColor: changed ? palette.accent : nil,
            isExpandable: variable.reference > 0,
            isExpandedByDefault: false,
            children: childNodes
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
        let tabH: CGFloat = 26
        let palette = ChillPalette.of(theme)
        var tx: CGFloat = 6
        for (mode, btn) in modeButtons {
            let isSelected = mode == activeMode
            btn.normalColor = isSelected ? palette.accent : theme.controlFill
            btn.textColor = isSelected ? SIMD4(1, 1, 1, 1) : theme.textPrimary
            let sz = btn.sizeThatFits(CGSize(width: 90, height: 22))
            btn.frame = CGRect(x: tx, y: 2, width: max(48, sz.width), height: 22)
            btn.layout()
            tx += btn.frame.width + 4
        }

        let editH: CGFloat = editingMeta != nil ? 28 : 0
        let contentFrame = CGRect(x: 4, y: tabH + 2, width: max(0, bounds.width - 8),
                                  height: max(0, bounds.height - tabH - editH - 6))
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
            editBar.frame = CGRect(x: 4, y: bounds.height - editH - 2, width: max(0, bounds.width - 8), height: editH)
            editField.frame = CGRect(x: 2, y: 2, width: max(40, editBar.bounds.width - 26), height: 22)
            editField.layout()
            editCancelBtn.frame = CGRect(x: editBar.bounds.width - 22, y: 3, width: 20, height: 20)
            editCancelBtn.layout()
            editBar.layout()
        } else {
            editBar.frame = .zero
        }
    }
}

// MARK: - Hover Popup Widget

private final class DebugValuePopupWidget: Widget {
    private let card = Surface(.panel)
    private let border = RectangleWidget()
    private let titleLabel: Label
    private let popOutBtn: IconButton
    private let closeBtn: IconButton
    private let body: DebugValueInspectorBody
    private let anchor: CGPoint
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
        let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
        self.titleLabel = Label(mono, rootExpression, size: 12, role: .primary)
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
        self.popOutBtn = IconButton(.splitHorizontal, side: 20, iconSize: 11, accessibility: "Open in Floating Window") {}
        self.closeBtn = IconButton(.close, side: 20, iconSize: 10, accessibility: "Close") {}
        super.init()

        border.isHitTestVisible = false
        border.cornerRadius = 7
        titleLabel.isHitTestVisible = false

        addChild(border)
        addChild(card)
        card.addChild(titleLabel)
        card.addChild(popOutBtn)
        card.addChild(closeBtn)
        card.addChild(body)

        popOutBtn.onPress = { [weak self] in
            guard let self else { return }
            onPopOut(self.body.rootVariable, rootExpression, self.cardFrame)
        }
        closeBtn.onPress = onClose
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { isPointerInside = true }
    override func hoverEnded() { isPointerInside = false }

    override func hitTest(_ point: CGPoint) -> Widget? {
        guard cardFrame.contains(point) else { return nil }
        return super.hitTest(point)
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
        let w: CGFloat = min(440, max(280, bounds.width - 24))
        let h: CGFloat = min(300, max(180, bounds.height - 40))
        let x = max(8, min(anchor.x, bounds.width - w - 8))
        // Just under the hovered line, so reaching the card crosses as little code as possible.
        let belowY = anchor.y + 12
        let y = (belowY + h <= bounds.height - 8) ? belowY : max(8, anchor.y - h - 12)
        cardFrame = CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)

        border.frame = cardFrame.insetBy(dx: -1, dy: -1)
        border.color = theme.dividerColor
        card.frame = cardFrame

        let headerH: CGFloat = 26
        titleLabel.frame = CGRect(x: 10, y: 0, width: max(40, w - 62), height: headerH)
        titleLabel.layout()
        popOutBtn.frame = CGRect(x: w - 48, y: 3, width: 20, height: 20)
        popOutBtn.layout()
        closeBtn.frame = CGRect(x: w - 24, y: 3, width: 20, height: 20)
        closeBtn.layout()
        body.frame = CGRect(x: 0, y: headerH, width: w, height: max(0, h - headerH))
        body.layout()
        card.layout()
    }
}

// MARK: - Resizable, Pinnable Floating Window

private final class DebugValueFloatingWindow: Widget {
    private let card = Surface(.panel)
    private let border = RectangleWidget()
    private let headerBg = RectangleWidget()
    private let titleLabel: Label
    private let pinBtn: ButtonWidget
    private let closeBtn: IconButton
    private let resizeGrip = RectangleWidget()
    private let body: DebugValueInspectorBody

    private(set) var isPinned = true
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
        let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
        self.titleLabel = Label(mono, rootExpression, size: 12, role: .primary)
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
        self.pinBtn = ButtonWidget(textRenderer: renderer)
        self.pinBtn.label = "Pinned"
        self.pinBtn.fontSize = 11
        self.closeBtn = IconButton(.close, side: 20, iconSize: 10, accessibility: "Close Window") {}
        super.init()

        border.isHitTestVisible = false
        border.cornerRadius = 7
        headerBg.isHitTestVisible = false
        titleLabel.isHitTestVisible = false
        resizeGrip.isHitTestVisible = false
        resizeGrip.cornerRadius = 2

        addChild(border)
        addChild(card)
        card.addChild(headerBg)
        card.addChild(titleLabel)
        card.addChild(pinBtn)
        card.addChild(closeBtn)
        card.addChild(body)
        card.addChild(resizeGrip)

        pinBtn.onPress = { [weak self] in
            guard let self else { return }
            self.isPinned.toggle()
            self.pinBtn.label = self.isPinned ? "Pinned" : "Pin"
            self.setNeedsLayout()
        }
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

    override func hitTest(_ point: CGPoint) -> Widget? {
        guard windowFrame.contains(point) else { return nil }
        return super.hitTest(point)
    }

    override func cursor(at localPoint: CGPoint) -> UICursor? {
        let localInCard = CGPoint(x: localPoint.x - windowFrame.minX, y: localPoint.y - windowFrame.minY)
        if localInCard.x >= windowFrame.width - 14 && localInCard.y >= windowFrame.height - 14 {
            return .resizeHorizontal
        }
        if localInCard.y <= 28 {
            return .grab
        }
        return nil
    }

    override func pointerDown(_ event: PointerEvent) -> Bool {
        guard event.button == .primary else { return false }
        let localInCard = CGPoint(x: event.position.x - windowFrame.minX, y: event.position.y - windowFrame.minY)
        if localInCard.x >= windowFrame.width - 14 && localInCard.y >= windowFrame.height - 14 {
            dragMode = .resize(startPoint: event.position, startSize: windowFrame.size)
            return true
        }
        if localInCard.y <= 28 {
            dragMode = .move(startOffset: localInCard)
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
            setNeedsLayout()
        case .resize(let startPt, let startSize):
            let nw = max(280, min(bounds.width - windowFrame.minX, startSize.width + (event.position.x - startPt.x)))
            let nh = max(200, min(bounds.height - windowFrame.minY, startSize.height + (event.position.y - startPt.y)))
            windowFrame.size = CGSize(width: nw.rounded(), height: nh.rounded())
            setNeedsLayout()
        }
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

        border.frame = windowFrame.insetBy(dx: -1, dy: -1)
        border.color = isPinned ? theme.accent : theme.dividerColor
        card.frame = windowFrame

        let w = windowFrame.width
        let h = windowFrame.height
        let headerH: CGFloat = 28
        headerBg.frame = CGRect(x: 0, y: 0, width: w, height: headerH)
        headerBg.color = theme.controlFill

        let palette = ChillPalette.of(theme)
        pinBtn.normalColor = isPinned ? palette.accent : theme.controlFill
        pinBtn.textColor = isPinned ? SIMD4(1, 1, 1, 1) : theme.textPrimary
        let pinSize = pinBtn.sizeThatFits(CGSize(width: 70, height: 22))
        titleLabel.frame = CGRect(x: 10, y: 0, width: max(40, w - pinSize.width - 42), height: headerH)
        titleLabel.layout()
        pinBtn.frame = CGRect(x: w - pinSize.width - 28, y: 3, width: pinSize.width, height: 22)
        pinBtn.layout()
        closeBtn.frame = CGRect(x: w - 24, y: 4, width: 20, height: 20)
        closeBtn.layout()

        body.frame = CGRect(x: 0, y: headerH, width: w, height: max(0, h - headerH - 6))
        body.layout()

        resizeGrip.frame = CGRect(x: w - 10, y: h - 10, width: 8, height: 8)
        resizeGrip.color = theme.dividerColor
        card.layout()
    }
}
