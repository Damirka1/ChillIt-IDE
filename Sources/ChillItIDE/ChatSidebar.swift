import AlloyApp
import ChillItCore
import Foundation

/// A line of the chat list.
enum ChatListRow: Equatable {
    enum State: Equatable { case none, unread, working, asks }

    struct Project: Equatable {
        /// `ChatLibrary.key`; nil for chats without a project.
        var key: String?
        var path: String?
        var name: String
        /// Tells projects with one name apart.
        var detail = ""
        var isOpen = false
        var isCollapsed = false
        /// A chat inside a collapsed project works, asks or was answered.
        var state = State.none
    }

    struct Chat: Equatable {
        var id: UUID
        var title: String
        var mark: String
        var state = State.none
        var isPinned = false
        var isShown = false
        /// Where a search found the words.
        var found: String?
        var project = ""
    }

    case project(Project)
    case chat(Chat)
    case more(key: String?, count: Int)
    case note(String)

    /// Chats shown per project before "Show more".
    static let limit = 8

    static func name(of path: String?) -> String {
        guard let path else { return L("No project") }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    /// The list: the open project first, then the others by their last used chat; pinned chats on top of a project.
    static func list(_ summaries: [ChatSummary], open: String?, shown: UUID, collapsed: Set<String>, expanded: Set<String>,
                     state: (ChatSummary) -> State, now: Date = Date()) -> [ChatListRow] {
        var order: [String?] = open.map { [ChatLibrary.key($0)] } ?? []
        var groups: [String?: [ChatSummary]] = [:]
        var paths: [String?: String] = [:]
        if let open { paths[ChatLibrary.key(open)] = open }
        for summary in summaries {
            let key = ChatLibrary.key(summary.project)
            if groups[key] == nil, !order.contains(key) { order.append(key) }
            groups[key, default: []].append(summary)
            if paths[key] == nil { paths[key] = summary.project }
        }
        let names = Dictionary(grouping: order.compactMap { paths[$0] }) { name(of: $0).lowercased() }
        var rows: [ChatListRow] = []
        for key in order {
            let path = paths[key], chats = groups[key] ?? []
            let id = key ?? ""
            var project = Project(key: key, path: path, name: name(of: path))
            if let path, (names[project.name.lowercased()]?.count ?? 0) > 1 {
                project.detail = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            }
            project.isOpen = open != nil && key == ChatLibrary.key(open)
            project.isCollapsed = collapsed.contains(id)
            if project.isCollapsed {
                let states = chats.map(state)
                project.state = states.contains(.asks) ? .asks : states.contains(.working) ? .working : states.contains(.unread) ? .unread : .none
                rows.append(.project(project))
                continue
            }
            rows.append(.project(project))
            let sorted = chats.filter(\.isPinned) + chats.filter { !$0.isPinned }
            let isAll = expanded.contains(id) || sorted.count <= limit + 1
            for (index, summary) in sorted.enumerated() where isAll || index < limit || summary.id == shown {
                rows.append(.chat(chat(summary, shown: shown, state: state(summary), now: now)))
            }
            if !isAll {
                let hidden = sorted.dropFirst(limit).count { $0.id != shown }
                if hidden > 0 { rows.append(.more(key: key, count: hidden)) }
            }
        }
        return rows
    }

    /// What a search shows: chats with the words in their title first, then the ones that say them.
    static func matches(_ query: String, in summaries: [ChatSummary], texts: [UUID: String], shown: UUID,
                        state: (ChatSummary) -> State, now: Date = Date()) -> [ChatListRow] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let titled = summaries.filter { summary in
            let text = (summary.title + " " + name(of: summary.project)).lowercased()
            return words.allSatisfy(text.contains)
        }
        let ids = Set(titled.map(\.id))
        let rows = (titled + summaries.filter { !ids.contains($0.id) && texts[$0.id] != nil }).map { summary -> ChatListRow in
            var row = chat(summary, shown: shown, state: state(summary), now: now)
            row.found = texts[summary.id] ?? ""
            row.project = name(of: summary.project)
            return .chat(row)
        }
        return rows.isEmpty ? [.note(L("No chats with these words"))] : rows
    }

    private static func chat(_ summary: ChatSummary, shown: UUID, state: State, now: Date) -> Chat {
        let mark = switch state {
        case .asks: L("asks")
        case .working: L("working")
        case .none, .unread: summary.age(now: now)
        }
        return Chat(id: summary.id, title: summary.title, mark: mark, state: summary.id == shown && state == .unread ? .none : state,
                    isPinned: summary.isPinned, isShown: summary.id == shown)
    }
}

/// Chats by project, in place of the project tree.
final class ChatSidebar: Widget {
    var onOpen: (UUID) -> Void = { _ in }
    /// A new chat in this project; nil is one without a project.
    var onNewChat: (_ path: String?) -> Void = { _ in }
    var onChooseProject: (_ anchor: CGPoint, _ anchorTop: CGFloat) -> Void = { _, _ in }
    var onChatMenu: (UUID, CGPoint) -> Void = { _, _ in }
    var onLeave: () -> Void = {}
    var onEscape: () -> Void = {}
    var openPath: () -> String? = { nil }
    var shownChat: () -> UUID? = { nil }
    var wake: @Sendable () -> Void = {}

    private let renderer: TextRenderer
    private let library: ChatLibrary
    private let title: Label
    private let newButton: IconButton
    private let projectButton: IconButton
    private let searchBorder = RectangleWidget()
    private let searchFill = RectangleWidget()
    private let searchIcon = AssetIcon(.glyph("search"), size: 14, fallbackSymbol: .search)
    private let searchField: ChatSearchField
    private let list: VirtualListWidget
    private let footerDivider = Surface(.divider)
    private let leaveRow: ChatFooterRow
    private(set) var rows: [ChatListRow] = []
    private var collapsed: Set<String>
    private var expanded: Set<String> = []
    private var searchFocused = false
    private var isStale = true
    private var lastReload = Date.distantPast
    private static let collapsedKey = "workspace.chats.collapsed"

    var field: TextField { searchField }
    var query: String { searchField.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(renderer: TextRenderer, library: ChatLibrary) {
        self.renderer = renderer
        self.library = library
        title = Label(FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer, L("Chats"), size: 13)
        newButton = IconButton(.plus, glyph: "plus", side: 24, iconSize: 14, accessibility: L("New chat")) {}
        projectButton = IconButton(.folder, glyph: "chevron-down", side: 24, iconSize: 14, accessibility: L("New chat in another project")) {}
        searchField = ChatSearchField(textRenderer: renderer, placeholder: L("Search chats"))
        list = VirtualListWidget(itemCount: 0, rowHeight: 30, rowSpacing: 0) { _ in Widget() }
        leaveRow = ChatFooterRow(renderer, title: L("Back to the editor"))
        collapsed = Preferences.isReadOnly ? [] : Set(UserDefaults.standard.stringArray(forKey: Self.collapsedKey) ?? [])
        super.init()
        clipsToBounds = true
        searchField.fontSize = 12.5
        searchField.showsBackground = false
        for w in [title, searchBorder, searchFill, searchIcon] as [Widget] { w.isHitTestVisible = false }
        for w in [title, newButton, projectButton, searchBorder, searchFill, searchIcon, searchField, list, footerDivider, leaveRow] as [Widget] {
            addChild(w)
        }
        newButton.onPress = { [weak self] in self.map { $0.onNewChat($0.openPath()) } }
        projectButton.onPress = { [weak self] in
            guard let self else { return }
            let frame = projectButton.absoluteFrame
            onChooseProject(CGPoint(x: frame.minX, y: frame.maxY + 4), frame.minY)
        }
        leaveRow.onPress = { [weak self] in self?.onLeave() }
        searchField.onChange = { [weak self] _ in self?.search() }
        searchField.onSubmit = { [weak self] _ in
            guard let self, !query.isEmpty else { return }
            for case .chat(let chat) in rows { return onOpen(chat.id) }
        }
        searchField.onFocusChange = { [weak self] in self?.searchFocused = $0; self?.setNeedsLayout() }
        searchField.onEscape = { [weak self] in
            guard let self else { return }
            if searchField.text.isEmpty { onEscape() } else { searchField.text = ""; search() }
        }
        searchField.onStep = { [weak self] in self?.step($0) }
    }

    /// The chat below (1) or above (-1) the shown one.
    func step(_ delta: Int) {
        let ids = rows.compactMap { row -> UUID? in if case .chat(let chat) = row { chat.id } else { nil } }
        guard !ids.isEmpty else { return }
        let index = shownChat().flatMap(ids.firstIndex(of:)) ?? (delta > 0 ? -1 : 0)
        onOpen(ids[(index + delta + ids.count) % ids.count])
    }

    private func search() {
        library.find(query, wake: wake)
        list.contentOffset = .zero
        changed()
    }

    /// The list is made anew in the next frame.
    func changed() {
        isStale = true
        requestAnimationTick()
    }

    /// Called every frame; "5 min" grows old by itself.
    func update() {
        guard isStale || Date().timeIntervalSince(lastReload) > 30 else { return }
        isStale = false
        lastReload = Date()
        let library = library
        func state(_ summary: ChatSummary) -> ChatListRow.State {
            if let session = library.opened(summary.id) {
                if session.isWaiting { return .asks }
                if session.isStreaming { return .working }
            }
            return summary.isUnread ? .unread : .none
        }
        let shown = shownChat() ?? UUID()
        let next = query.isEmpty
            ? ChatListRow.list(library.summaries, open: openPath(), shown: shown, collapsed: collapsed, expanded: expanded, state: state)
            : ChatListRow.matches(query, in: library.summaries, texts: library.found, shown: shown, state: state)
        guard next != rows else { return }
        rows = next
        list.rowHeight = query.isEmpty ? 30 : 46
        list.reloadData(itemCount: rows.count) { [weak self] index in self?.makeRow(index) ?? Widget() }
        setNeedsLayout()
    }

    private func makeRow(_ index: Int) -> Widget {
        guard rows.indices.contains(index) else { return Widget() }
        let model = rows[index]
        let row = ChatListRowWidget(renderer: renderer, row: model)
        switch model {
        case .project(let project):
            row.onPress = { [weak self] in self?.toggle(project.key ?? "") }
            row.onAction = { [weak self] _ in self?.onNewChat(project.path) }
        case .chat(let chat):
            row.onPress = { [weak self] in self?.onOpen(chat.id) }
            row.onAction = { [weak self] in self?.onChatMenu(chat.id, $0) }
            row.onContextMenu = { [weak self] in self?.onChatMenu(chat.id, $0) }
        case .more(let key, _):
            row.onPress = { [weak self] in
                self?.expanded.insert(key ?? "")
                self?.changed()
            }
        case .note: break
        }
        return row
    }

    private func toggle(_ key: String) {
        if collapsed.remove(key) == nil { collapsed.insert(key) }
        Preferences.set(collapsed.sorted(), forKey: Self.collapsedKey)
        changed()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme), w = bounds.width
        let titleSize = title.layoutSize(CGSize(width: max(0, w - 80), height: 38))
        title.frame = CGRect(x: 12, y: 0, width: titleSize.width, height: 38)
        projectButton.frame = CGRect(x: w - 32, y: 7, width: 24, height: 24)
        newButton.frame = CGRect(x: w - 58, y: 7, width: 24, height: 24)
        let box = CGRect(x: 10, y: 40, width: max(0, w - 20), height: 28)
        searchBorder.frame = box
        searchBorder.cornerRadius = 6
        searchBorder.color = searchFocused ? palette.accent : palette.border
        searchFill.frame = box.insetBy(dx: 1, dy: 1)
        searchFill.cornerRadius = 5
        searchFill.color = palette.island
        searchIcon.color = palette.textMuted
        searchIcon.frame = CGRect(x: box.minX + 8, y: box.minY + 7, width: 14, height: 14)
        searchField.frame = CGRect(x: box.minX + 24, y: box.minY, width: max(0, box.width - 28), height: box.height)
        let footer: CGFloat = 36
        list.frame = CGRect(x: 0, y: 76, width: w, height: max(0, bounds.height - 76 - footer))
        footerDivider.frame = CGRect(x: 0, y: bounds.height - footer, width: w, height: 1)
        leaveRow.frame = CGRect(x: 6, y: bounds.height - footer + 4, width: max(0, w - 12), height: footer - 8)
        for child in children { child.layout() }
    }
}

/// Up and Down go through the chats, Escape clears the words and then leaves.
private final class ChatSearchField: TextField {
    var onEscape: () -> Void = {}
    var onStep: (Int) -> Void = { _ in }
    override var consumesEscapeKey: Bool { true }

    override func handleKey(_ event: KeyEvent) -> Bool {
        if event.phase == .down, event.modifiers.isEmpty {
            switch event.key {
            case .escape: onEscape(); return true
            case .up: onStep(-1); return true
            case .down: onStep(1); return true
            default: break
            }
        }
        return super.handleKey(event)
    }
}

private final class ChatFooterRow: Widget {
    var onPress: () -> Void = {}
    private let background = RectangleWidget()
    private let icon = AssetIcon(.glyph("arrow-left"), size: 14, fallbackSymbol: .chevronRight)
    private let label: Label
    private var hovered = false { didSet { setNeedsLayout() } }

    init(_ renderer: TextRenderer, title: String) {
        label = Label(renderer, title, size: 12.5, role: .secondary)
        super.init()
        cursor = .pointingHand
        accessibilityLabel = title
        for w in [background, icon, label] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 6
        background.color = hovered ? palette.hover : .zero
        icon.color = palette.textSecondary
        icon.frame = CGRect(x: 8, y: ((bounds.height - 14) / 2).rounded(), width: 14, height: 14)
        icon.layout()
        label.frame = CGRect(x: 30, y: 0, width: max(0, bounds.width - 34), height: bounds.height)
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

/// A project, a chat or "Show more". The button at the end shows under the pointer in place of the age.
private final class ChatListRowWidget: Widget {
    var onPress: () -> Void = {}
    /// The point is where its menu opens, in window coordinates.
    var onAction: (CGPoint) -> Void = { _ in }
    var onContextMenu: (CGPoint) -> Void = { _ in }

    private let row: ChatListRow
    private let background = RectangleWidget()
    private let icon: AssetIcon
    private let badge = RectangleWidget()
    private let letter: Label
    private let dot = RectangleWidget()
    private let title: Label
    private let detail: Label
    private let mark: Label
    private let action: AssetIcon
    private var text = ""
    private var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }
    private var overAction = false { didSet { if overAction != oldValue { setNeedsLayout() } } }

    init(renderer: TextRenderer, row: ChatListRow) {
        self.row = row
        let bold = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        letter = Label(bold, "", size: 10)
        detail = Label(renderer, "", size: 11, role: .muted)
        mark = Label(renderer, "", size: 11, role: .muted)
        var glyph = "pin", button = "more-vertical"
        switch row {
        case .project(let project):
            title = Label(bold, project.name, size: 12.5)
            detail.string = project.detail
            glyph = project.isCollapsed ? "chevron-right" : "chevron-down"
            button = "plus"
            text = project.name
        case .chat(let chat):
            title = Label(renderer, chat.title, size: 12.5)
            mark.string = chat.mark
            text = chat.title
            if let found = chat.found { detail.string = found.isEmpty ? chat.project : chat.project + " · " + found }
        case .more(_, let count):
            title = Label(renderer, L("Show \(count) more"), size: 12, role: .muted)
            text = title.string
        case .note(let note):
            title = Label(renderer, note, size: 12, role: .muted)
            text = note
        }
        icon = AssetIcon(.glyph(glyph), size: 12)
        action = AssetIcon(.glyph(button), size: 14)
        super.init()
        clipsToBounds = true
        accessibilityLabel = text
        if case .note = row { isHitTestVisible = false } else { cursor = .pointingHand }
        for w in [background, icon, badge, letter, dot, title, detail, mark, action] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    private var hasAction: Bool {
        switch row {
        case .project, .chat: true
        case .more, .note: false
        }
    }
    private var actionFrame: CGRect { CGRect(x: bounds.width - 34, y: ((bounds.height - 22) / 2).rounded(), width: 24, height: 22) }

    override var hoverHintText: String? {
        switch row {
        case .project(let project): overAction ? L("New chat in \(project.name)") : project.path
        case .chat(let chat): overAction ? nil : chat.title
        case .more, .note: nil
        }
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    private func place(_ label: Label, x: CGFloat, y: CGFloat = 0, width: CGFloat, height: CGFloat) {
        label.frame = CGRect(x: x, y: y, width: max(0, width), height: height)
        label.layout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme), h = bounds.height
        background.frame = CGRect(x: 6, y: 1, width: max(0, bounds.width - 12), height: h - 2)
        background.cornerRadius = 6
        background.color = hovered && hasAction ? palette.hover : .zero
        badge.frame = .zero
        letter.frame = .zero
        dot.frame = .zero
        icon.frame = .zero
        action.color = overAction ? palette.text : palette.textSecondary
        let showsAction = hovered && hasAction
        action.frame = showsAction ? CGRect(x: actionFrame.midX - 7, y: (h / 2 - 7).rounded(), width: 14, height: 14) : .zero
        action.layout()

        func show(_ state: ChatListRow.State, x: CGFloat, y: CGFloat) {
            guard state != .none else { return }
            dot.frame = CGRect(x: x, y: (y - 3.5).rounded(), width: 7, height: 7)
            dot.cornerRadius = 3.5
            dot.color = switch state {
            case .asks: palette.warning
            case .working: palette.success
            case .unread, .none: palette.accent
            }
        }

        switch row {
        case .project(let project):
            icon.color = palette.textMuted
            icon.frame = CGRect(x: 12, y: ((h - 12) / 2).rounded(), width: 12, height: 12)
            icon.layout()
            badge.frame = CGRect(x: 29, y: ((h - 16) / 2).rounded(), width: 16, height: 16)
            badge.cornerRadius = 4
            badge.color = project.path == nil ? palette.textMuted : ChillPalette.projectAccent(for: project.name)
            letter.spans = [TextSpan(project.path == nil ? "–" : project.name.first.map { String($0).uppercased() } ?? "?", color: SIMD4(1, 1, 1, 1))]
            let size = letter.layoutSize(CGSize(width: 16, height: 16))
            letter.frame = CGRect(x: 29 + ((16 - size.width) / 2).rounded(), y: badge.frame.minY, width: size.width, height: 16)
            letter.layout()
            let right = bounds.width - 38
            title.setString(project.name, truncatingTo: max(0, right - 52))
            let width = min(title.layoutSize(CGSize(width: 1000, height: h)).width, max(0, right - 52))
            place(title, x: 52, width: width, height: h)
            place(detail, x: 52 + width + 6, width: right - 58 - width, height: h)
            mark.frame = .zero
            show(project.state, x: bounds.width - 24, y: showsAction ? -20 : h / 2)
        case .chat(let chat):
            if chat.isShown { background.color = palette.selectionActive }
            let isFound = chat.found != nil
            let line: CGFloat = isFound ? 24 : h, x: CGFloat = isFound ? 24 : 52
            show(chat.state, x: x - 14, y: isFound ? 13 : h / 2)
            mark.role = chat.state == .asks ? .warning : .muted
            let markW = showsAction ? 18 : ceil(mark.layoutSize(CGSize(width: 90, height: line)).width)
            var right = bounds.width - 14 - markW
            if showsAction { mark.frame = .zero } else { place(mark, x: right, y: isFound ? 2 : 0, width: markW + 1, height: line) }
            if chat.isPinned {
                right -= 16
                icon.color = palette.textMuted
                icon.frame = CGRect(x: right, y: ((line - 12) / 2).rounded() + (isFound ? 2 : 0), width: 12, height: 12)
                icon.layout()
            }
            title.setString(chat.title, truncatingTo: max(0, right - 8 - x))
            place(title, x: x, y: isFound ? 2 : 0, width: right - 8 - x, height: line)
            if isFound {
                let width = bounds.width - x - 14
                detail.setString(chat.found!.isEmpty ? chat.project : chat.project + " · " + chat.found!, truncatingTo: max(0, width))
                place(detail, x: x, y: 24, width: width, height: 18)
            } else {
                detail.frame = .zero
            }
        case .more:
            place(title, x: 52, width: bounds.width - 60, height: h)
            detail.frame = .zero
            mark.frame = .zero
            if hovered { background.color = palette.hover }
        case .note:
            place(title, x: 16, width: bounds.width - 24, height: h)
            detail.frame = .zero
            mark.frame = .zero
        }
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { hovered = true }
    override func hoverEnded() { hovered = false; overAction = false }
    override func hoverMoved(to localPoint: CGPoint) { overAction = hasAction && actionFrame.contains(localPoint) }

    override func pointerDown(_ event: PointerEvent) -> Bool {
        if event.button == .secondary {
            onContextMenu(windowPoint(event.position))
            return true
        }
        return super.pointerDown(event)
    }

    private func windowPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: absoluteFrame.minX + point.x, y: absoluteFrame.minY + point.y)
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard bounds.contains(localPoint) else { return true }
        if hasAction, hovered, actionFrame.contains(localPoint) {
            onAction(windowPoint(CGPoint(x: actionFrame.minX, y: actionFrame.maxY)))
        } else {
            onPress()
        }
        return true
    }
}
