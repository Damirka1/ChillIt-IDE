import AlloyApp
import ChillItCore
import Foundation

/// Browser and connection editor hosted in the right tool panel.
/// Connections outlive this panel and are owned by the workspace.
final class DatabasePane: Widget {
    var onConnect: (DBProfile, String, Bool, Bool) -> Void = { _, _, _, _ in }
    var onSave: (DBProfile, String) -> Void = { _, _ in }
    var onDelete: (DBProfile) -> Void = { _ in }
    var onDisconnect: (DBProfile) -> Void = { _ in }
    var onRefresh: (DBProfile) -> Void = { _ in }
    var onConsole: (DBProfile) -> Void = { _ in }
    var onTable: (DBProfile, DBTable) -> Void = { _, _ in }
    var onSQL: (DBProfile, String) -> Void = { _, _ in }
    var onAI: (DBProfile, DBTable) -> Void = { _, _ in }
    var onChooseFile: (Bool, @escaping (String) -> Void) -> Void = { _, _ in }
    var onInstallDriver: (DBEngine, Bool) -> Void = { _, _ in }
    var onCancelDownload: () -> Void = {}
    var presentMenu: (CGPoint, CGFloat, [DropdownMenuOverlay.Item]) -> Void = { _, _, _ in }

    private let renderer: TextRenderer
    private let tree: TreeViewWidget
    private let add = IconButton(.plus, accessibility: L("New connection")) {}
    private let toggle = IconButton(.play, accessibility: L("Connect")) {}
    private let refresh = IconButton(.refresh, accessibility: L("Refresh")) {}
    private let console = IconButton(.terminal, accessibility: L("New SQL console")) {}
    private let collapse = IconButton(.minus, glyph: "collapse-all", accessibility: L("Collapse all")) {}
    private let more = IconButton(.settings, glyph: "more-vertical", accessibility: L("More actions")) {}
    private let filter: TextField
    private let empty: Label
    private let start: PrimaryButton
    private let status: Label
    private let statusScroll = ScrollViewWidget()
    private let progressTrack = RectangleWidget()
    private let progressFill = RectangleWidget()
    private let cancelDownload = IconButton(.close, side: 20, iconSize: 12, accessibility: L("Cancel")) {}
    private var downloadProgress: Double?
    private let separator = Surface(.divider)
    private var editor: DatabaseConnectionEditor?
    private var formScroll: ScrollViewWidget?
    private var profiles: [DBProfile] = []
    private var tables: [String: [DBTable]] = [:]
    private var busy: Set<String> = []
    private var lastClick: (key: Key, time: TimeInterval)?
    private var expandedBeforeSearch: Set<AnyHashable>?

    // Components are kept separate since quoted database names may contain dots.
    private struct Key: Hashable {
        let id: String
        var schema: String?
        var views: Bool?
        var table: String?
        var column: String?
    }

    private var selection: Key? { tree.selectedID as? Key }
    private var selectedProfile: DBProfile? {
        profiles.first { $0.id == selection?.id }
    }

    init(renderer: TextRenderer) {
        self.renderer = renderer
        tree = TreeViewWidget(textRenderer: renderer, rowHeight: 24)
        filter = TextField(textRenderer: renderer, placeholder: L("Filter objects"))
        empty = Label(renderer, L("No connections"), size: 13, role: .secondary)
        start = PrimaryButton(renderer, title: L("New connection"), icon: "plus") {}
        status = Label(renderer, "", size: 12, role: .secondary)
        super.init()
        clipsToBounds = true
        empty.isHitTestVisible = false
        progressTrack.isHitTestVisible = false
        progressFill.isHitTestVisible = false
        cancelDownload.onPress = { [weak self] in self?.onCancelDownload() }
        status.wrapsContent = true
        statusScroll.setContent(status)
        statusScroll.bounces = false
        filter.inputTraits = .search
        filter.accessibilityLabel = L("Filter objects")
        filter.onChange = { [weak self] _ in self?.rebuild() }
        ChillIcons.shared.style(tree)
        tree.indentPerLevel = 12
        tree.iconSize = 15
        tree.isPanelFocused = true
        tree.animatesDisclosure = false
        tree.onSelect = { [weak self] _ in self?.syncActions() }
        tree.onActivate = { [weak self] id in
            if let key = id as? Key { self?.activate(key) }
        }
        tree.onContextMenu = { [weak self] id, point in
            self?.showMenu(at: point, key: id as? Key)
        }
        tree.onExpansionChange = { [weak self] id, expanded in
            guard let self, expanded, let key = id as? Key, key.table != nil else { return }
            self.rebuild()
        }
        add.onPress = { [weak self] in self?.newConnection() }
        start.onPress = add.onPress
        toggle.onPress = { [weak self] in
            if let self, let profile = self.selectedProfile { self.toggleConnection(profile) }
        }
        console.onPress = { [weak self] in
            if let self, let profile = self.selectedProfile { self.onConsole(profile) }
        }
        refresh.onPress = { [weak self] in
            if let self, let profile = self.selectedProfile { self.onRefresh(profile) }
        }
        collapse.onPress = { [weak self] in self?.tree.collapseAll() }
        more.onPress = { [weak self] in
            guard let self else { return }
            let frame = self.more.absoluteFrame
            self.showMenu(at: CGPoint(x: frame.maxX - 240, y: frame.maxY), key: self.selection)
        }
        rebuild()
    }

    func update(profiles: [DBProfile], tables: [String: [DBTable]], busy: Set<String>, message: String) {
        let newlyConnected = tables.keys.filter { self.tables[$0] == nil }
        self.profiles = profiles
        self.tables = tables
        self.busy = busy
        setStatus(message)
        if let editor { editor.setBusy(busy.contains(editor.original.id)) }
        for id in newlyConnected { tree.expandedIDs.insert(Key(id: id)) }
        rebuild()
    }

    func didConnect(_ id: String) {
        guard editor == nil || editor?.original.id == id else { return }
        editor = nil
        formScroll = nil
        filter.text = ""
        if tables[id] != nil { tree.expandedIDs.insert(Key(id: id)) }
        tree.selectedID = Key(id: id)
        rebuild()
        tree.reveal(Key(id: id))
    }

    func setDownloadProgress(_ fraction: Double?, message: String) {
        downloadProgress = fraction
        setStatus(message)
        editor?.refreshDriverStatus(downloading: fraction != nil)
        syncContent()
    }

    private func setStatus(_ message: String) {
        status.string = message
        statusScroll.contentOffset = .zero
        statusScroll.setNeedsLayout()
        setNeedsLayout()
    }

    private func newConnection() {
        let anchor = profiles.isEmpty ? start.absoluteFrame : add.absoluteFrame
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .folderOpen, title: L("Open SQLite file…")) { [weak self] in
                self?.edit(DBProfile(), browse: true)
            },
            .action(icon: .plus, title: L("Create SQLite file…")) { [weak self] in
                self?.edit(DBProfile(), create: true, browse: true)
            },
            .separator
        ]
        for engine in DBEngine.allCases where engine != .sqlite {
            items.append(.action(title: engine.rawValue) { [weak self] in self?.edit(DBProfile(engine: engine)) })
        }
        presentMenu(CGPoint(x: anchor.minX, y: anchor.maxY), 240, items)
    }

    private func edit(_ profile: DBProfile, create: Bool = false, browse: Bool = false) {
        let editing = profiles.contains { $0.id == profile.id }
        let form = DatabaseConnectionEditor(renderer: renderer, profile: profile, editing: editing, create: create)
        let scroll = ScrollViewWidget()
        scroll.bounces = false
        scroll.setContent(form)
        form.onFocus = { [weak scroll] field in scroll?.scrollToReveal(field) }
        form.onChooseFile = onChooseFile
        form.onInstallDriver = onInstallDriver
        form.onError = { [weak self] in self?.setStatus($0) }
        form.onCancel = { [weak self] in
            self?.editor = nil
            self?.formScroll = nil
            self?.setStatus("")
            self?.rebuild()
        }
        form.onSubmit = { [weak self] action, draft, password, create in
            guard let self, !self.busy.contains(draft.id) else { return }
            switch action {
            case .save: self.onSave(draft, password)
            case .connect, .test: self.onConnect(draft, password, create, action == .test)
            }
        }
        editor = form
        formScroll = scroll
        setStatus("")
        syncContent()
        if browse { form.chooseFile() }
    }

    private func toggleConnection(_ profile: DBProfile) {
        guard !busy.contains(profile.id) else { return }
        if tables[profile.id] != nil {
            onDisconnect(profile)
        } else if profile.engine != .sqlite && !profile.rememberPassword {
            edit(profile)
        } else {
            onConnect(profile, "", false, false)
        }
    }

    private func table(for key: Key) -> DBTable? {
        guard let name = key.table else { return nil }
        return tables[key.id]?.first { $0.name == name && $0.schema == key.schema && $0.isView == key.views }
    }

    private func activate(_ key: Key) {
        let now = ProcessInfo.processInfo.systemUptime
        guard lastClick?.key == key, now - (lastClick?.time ?? 0) <= 0.45 else {
            lastClick = (key, now)
            return
        }
        lastClick = nil
        guard let profile = selectedProfile, !busy.contains(profile.id) else { return }
        if tables[profile.id] == nil {
            toggleConnection(profile)
        } else if let table = table(for: key) {
            onTable(profile, table)
        } else if key.schema == nil {
            onConsole(profile)
        } else {
            tree.toggleExpanded(key)
        }
    }

    private func showMenu(at point: CGPoint, key: Key?) {
        guard let key, let profile = profiles.first(where: { $0.id == key.id }) else {
            newConnection()
            return
        }
        let connected = tables[key.id] != nil
        let ready = !busy.contains(key.id)
        var items: [DropdownMenuOverlay.Item] = []
        if let table = table(for: key) {
            let name = profile.engine.qualified(table)
            let fullName = key.column.map { name + "." + profile.engine.quoted($0) } ?? name
            let column = key.column.map { profile.engine.quoted($0) } ?? "*"
            items += [
                .action(icon: .file, title: L("View data"), enabled: ready) { [weak self] in self?.onTable(profile, table) },
                .action(icon: .code, title: L("Generate SELECT"), enabled: ready) { [weak self] in
                    self?.onSQL(profile, "SELECT " + column + "\nFROM " + name + ";")
                },
                .action(title: L("Copy qualified name")) { [weak self] in
                    self?.resolvedInputHandler?.platform.clipboardString = fullName
                }
            ]
            if let ddl = table.ddl, !ddl.isEmpty {
                items.append(.action(title: L("Show DDL")) { [weak self] in self?.onSQL(profile, ddl) })
            }
            items.append(.action(title: L("Ask AI about schema…")) { [weak self] in self?.onAI(profile, table) })
            items.append(.separator)
        }
        items.append(.action(icon: .terminal, title: L("New SQL console"), enabled: ready && connected) {
            [weak self] in self?.onConsole(profile)
        })
        items.append(.action(icon: .refresh, title: L("Refresh"), enabled: ready && connected) {
            [weak self] in self?.onRefresh(profile)
        })
        items.append(.action(icon: connected ? .stop : .play, title: connected ? L("Disconnect") : L("Connect"), enabled: ready) {
            [weak self] in self?.toggleConnection(profile)
        })
        items.append(.separator)
        items.append(.action(icon: .pencil, title: L("Edit connection"), enabled: ready) {
            [weak self] in self?.edit(profile)
        })
        items.append(.action(title: L("Duplicate connection")) { [weak self] in
            var copy = profile
            copy.id = UUID().uuidString
            copy.name += " (2)"
            copy.rememberPassword = false
            self?.edit(copy)
        })
        items.append(.action(icon: .trash, title: L("Remove connection…"), enabled: ready) { [weak self] in
            self?.presentMenu(point, 240, [
                .action(icon: .trash, title: L("Remove connection")) { [weak self] in self?.onDelete(profile) },
                .action(title: L("Cancel")) {}
            ])
        })
        presentMenu(point, 240, items)
    }

    private func syncActions() {
        let profile = selectedProfile
        let active = profile.map { tables[$0.id] != nil } ?? false
        let ready = profile.map { !busy.contains($0.id) } ?? false
        toggle.symbol = active ? .stop : .play
        toggle.accessibilityLabel = active ? L("Disconnect") : L("Connect")
        toggle.iconTint = active ? ChillPalette.of(theme).danger : ChillPalette.of(theme).success
        toggle.isEnabled = ready
        console.isEnabled = ready && active
        refresh.isEnabled = ready && active
        more.isEnabled = profile != nil
    }

    private func syncContent() {
        var widgets: [Widget] = [separator, statusScroll]
        if downloadProgress != nil {
            widgets += [progressTrack, progressFill, cancelDownload]
        }
        if let formScroll {
            widgets.append(formScroll)
        } else if profiles.isEmpty {
            empty.string = L("No connections")
            widgets += [empty, start]
        } else {
            widgets += [add, toggle, refresh, console, collapse, more, filter]
            if tree.nodes.isEmpty {
                empty.string = L("No matches")
                widgets.append(empty)
            } else {
                widgets.append(tree)
            }
        }
        replaceChildren(widgets)
        setNeedsLayout()
    }

    private func rebuild() {
        let query = filter.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty, let previous = expandedBeforeSearch {
            tree.expandedIDs = previous
            expandedBeforeSearch = nil
        } else if !query.isEmpty && expandedBeforeSearch == nil {
            expandedBeforeSearch = tree.expandedIDs
        }
        let palette = ChillPalette.of(theme)
        var roots: [TreeViewWidget.Node] = []
        for profile in profiles {
            let id = profile.id
            let objects = tables[id]
            let showAll = query.isEmpty || profile.name.localizedCaseInsensitiveContains(query)
            let matches = (objects ?? []).filter { table in
                showAll || table.schema.localizedCaseInsensitiveContains(query) ||
                    table.name.localizedCaseInsensitiveContains(query) ||
                    table.columns.contains { $0.name.localizedCaseInsensitiveContains(query) }
            }
            guard showAll || !matches.isEmpty else { continue }
            let children = schemaNodes(id, matches, query: query)
            let color = busy.contains(id) ? palette.warning : (objects == nil ? palette.textMuted : palette.success)
            let suffix = profile.readOnly ? " · RO" : ""
            let hint = busy.contains(id) ? L("Working…") : profile.engine.rawValue + suffix
            roots.append(.init(id: Key(id: id), title: profile.name, icon: .terminal, iconColor: color,
                               isExpandedByDefault: false, children: children, trailingText: hint))
        }
        tree.nodes = roots
        if !query.isEmpty {
            var expanded = tree.expandedIDs
            func expandMatches(_ nodes: [TreeViewWidget.Node]) {
                for node in nodes {
                    if !node.children.isEmpty { expanded.insert(node.id) }
                    expandMatches(node.children)
                }
            }
            expandMatches(roots)
            tree.expandedIDs = expanded
        }
        if !roots.contains(where: { ($0.id as? Key)?.id == selection?.id }) {
            tree.selectedID = roots.first?.id
        }
        syncActions()
        syncContent()
    }

    private func schemaNodes(_ id: String, _ tables: [DBTable], query: String) -> [TreeViewWidget.Node] {
        let grouped = Dictionary(grouping: tables, by: \.schema)
        var schemas: [TreeViewWidget.Node] = []
        for schema in grouped.keys.sorted() {
            let entries = grouped[schema] ?? []
            var folders: [TreeViewWidget.Node] = []
            for views in [false, true] {
                let children = entries.filter { $0.isView == views }.map { table in
                    tableNode(id, table, query: query)
                }
                guard !children.isEmpty else { continue }
                let key = Key(id: id, schema: schema, views: views)
                folders.append(.init(id: key, title: views ? L("Views") : L("Tables"), icon: .folder,
                                     expandedIcon: .folderOpen, children: children, trailingText: String(children.count)))
            }
            if schema.isEmpty {
                schemas += folders
            } else {
                schemas.append(.init(id: Key(id: id, schema: schema), title: schema, icon: .folder,
                                     expandedIcon: .folderOpen, isExpandedByDefault: grouped.count == 1, children: folders))
            }
        }
        return schemas
    }

    private func tableNode(_ id: String, _ table: DBTable, query: String) -> TreeViewWidget.Node {
        let key = Key(id: id, schema: table.schema, views: table.isView, table: table.name)
        let searchColumns = !query.isEmpty && !table.name.localizedCaseInsensitiveContains(query)
        var columns: [TreeViewWidget.Node] = []
        if tree.isExpanded(key) || searchColumns {
            for column in table.columns {
                if searchColumns && !column.name.localizedCaseInsensitiveContains(query) { continue }
                var fieldKey = key
                fieldKey.column = column.name
                let type = column.type + (column.nullable ? "" : " · NOT NULL")
                columns.append(.init(id: fieldKey, title: column.name, iconColor: ChillPalette.of(theme).warning,
                                     badgeText: column.primaryKey ? "PK" : nil, trailingText: type))
            }
        }
        return .init(id: key, title: table.name, icon: table.isView ? .code : .sidebar,
                     isExpandable: !table.columns.isEmpty, isExpandedByDefault: false, children: columns)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        rebuild()
    }

    override func layoutSubviews() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let w = bounds.width
        let h = bounds.height
        func place(_ widget: Widget, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            widget.frame = CGRect(x: x, y: y, width: max(0, width), height: max(0, height))
            widget.layout()
        }
        let statusW = max(0, w - (downloadProgress != nil ? 48 : 24))
        let measured = status.layoutSize(CGSize(width: statusW, height: .greatestFiniteMagnitude))
        let barExtra: CGFloat = downloadProgress != nil ? 16 : 0
        let footer = (status.string.isEmpty && downloadProgress == nil) ? 0 : min(measured.height + 16 + barExtra, min(h * 0.28, 120))
        let bottom = h - footer
        place(separator, 0, bottom, w, footer > 0 ? 1 : 0)
        place(statusScroll, 12, bottom + 8, statusW, max(0, footer - 16 - barExtra))
        if let fraction = downloadProgress {
            let palette = ChillPalette.of(theme)
            let clamped = CGFloat(min(1, max(0, fraction)))
            let barY = h - 14
            let barW = max(0, w - 24)
            progressTrack.cornerRadius = 3
            progressTrack.color = palette.border
            place(progressTrack, 12, barY, barW, 6)
            progressFill.cornerRadius = 3
            progressFill.color = palette.accent
            place(progressFill, 12, barY, max(clamped > 0 ? 6 : 0, (barW * clamped).rounded()), 6)
            place(cancelDownload, w - 30, bottom + 6, 20, 20)
        }
        if let formScroll {
            place(formScroll, 0, 0, w, bottom)
        } else if profiles.isEmpty {
            let center = min(100, max(20, bottom / 3))
            let width = min(start.sizeThatFits(.zero).width, w - 16)
            let titleW = min(empty.width(of: empty.string) + 2, w - 16)
            place(empty, ((w - titleW) / 2).rounded(), center - 24, titleW, 22)
            place(start, ((w - width) / 2).rounded(), center + 8, width, 28)
        } else {
            let buttons = [add, toggle, refresh, console, collapse, more]
            let step = min(30, max(0, w - 12) / CGFloat(buttons.count))
            for (index, button) in buttons.enumerated() {
                let x = button === more ? w - step - 6 : 6 + CGFloat(index) * step
                place(button, x, 4, step, 28)
            }
            place(filter, 10, 38, w - 20, 28)
            if tree.nodes.isEmpty {
                place(empty, 12, 80, w - 24, 24)
            } else {
                place(tree, 4, 72, w - 8, bottom - 76)
            }
        }
    }
}
