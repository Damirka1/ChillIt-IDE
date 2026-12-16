import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// The Logcat tool window: the log of the chosen device, by default only the project's app.
final class LogcatPane: Widget {
    enum Scope: Equatable { case project, everything, app(String) }

    var onCollapse: () -> Void = {}
    var onMenu: (CGPoint, [DropdownMenuOverlay.Item]) -> Void = { _, _ in }
    var wake: @Sendable () -> Void = {}
    var sdk: AndroidSDK?
    /// The log is followed only while somebody can see it.
    var isShown = false { didSet { if isShown != oldValue { sync() } } }

    private(set) var scope: Scope = .project
    private(set) var level: AndroidLogLine.Level = .verbose
    private(set) var projectApp: String?
    var lines: [AndroidLogLine] { list.lines }

    private enum Event: Sendable {
        case projectApp(RunConfiguration, String?)
        case apps(String, [String])
    }

    private final class Inbox: Sendable {
        private let events = Mutex<[Event]>([])
        func post(_ event: Event) { events.withLock { $0.append(event) } }
        func take() -> [Event] { events.withLock { events in defer { events = [] }; return events } }
    }

    private let inbox = Inbox()
    private let title: Label
    private let appPill: RunConfigPill
    private let levelPill: RunConfigPill
    let search: TextField
    private let endButton = IconButton(.arrowDown, side: 24, iconSize: 14, accessibility: L("Scroll to the End")) {}
    private let clearButton = IconButton(.trash, side: 24, iconSize: 14, accessibility: L("Clear Logcat")) {}
    private let collapseButton = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide Logcat")) {}
    let list: LogcatList
    private let message: Label
    private let divider = Surface(.divider)
    private var device: AndroidDevice?
    private var configuration: RunConfiguration?
    private var installed: [String] = []
    private var log: AndroidLog?
    private var isAppMissing = false
    private var failure: String?

    init(renderer: TextRenderer) {
        title = Label(renderer, "Logcat", size: 13)
        appPill = RunConfigPill(label: Label(renderer, "", size: 12), purpose: L("Logcat App"))
        levelPill = RunConfigPill(label: Label(renderer, "", size: 12), purpose: L("Logcat Level"), showsDot: false)
        search = TextField(textRenderer: renderer, placeholder: L("Search: text, tag:Name, -word to hide"))
        search.fontSize = 12
        list = LogcatList(renderer: FontRegistry.shared.renderer(for: .mono) ?? renderer)
        message = Label(renderer, "", size: 12, role: .muted)
        message.wrapsContent = true
        super.init()
        clipsToBounds = true
        for widget in [title, message, divider] as [Widget] { widget.isHitTestVisible = false }
        for widget in [title, appPill, levelPill, search, endButton, clearButton, collapseButton, divider, list, message] as [Widget] { addChild(widget) }
        appPill.onPress = { [weak self] in self?.presentApps() }
        levelPill.onPress = { [weak self] in self?.presentLevels() }
        search.onChange = { [weak self] _ in self?.filterChanged() }
        endButton.onPress = { [weak self] in self?.list.scrollToEnd() }
        clearButton.onPress = { [weak self] in self?.log?.clear() }
        collapseButton.onPress = { [weak self] in self?.onCollapse() }
        list.onFollowChange = { [weak self] in self?.endButton.isOn = $0 }
        list.onMenu = { [weak self] in self?.presentLineMenu(at: $0) }
        endButton.isOn = true
        showFilter()
    }

    // MARK: - Device and app

    func setDevice(_ next: AndroidDevice?) {
        let old = device
        device = next
        guard old?.id != next?.id || old?.state != next?.state || old?.serial != next?.serial else { return }
        stop()
        if old?.id != next?.id {
            installed = []
            if case .app = scope { scope = .project }
        }
        sync()
    }

    /// The app of the selected run configuration is what the log shows by default.
    func setConfiguration(_ next: RunConfiguration?) {
        guard next != configuration else { return }
        configuration = next
        guard let next, next.kind == .android else {
            setProjectApp(nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [inbox, wake] in
            inbox.post(.projectApp(next, next.androidApplicationID))
            wake()
        }
    }

    /// The app was installed and started.
    func appLaunched(_ app: String) {
        setProjectApp(app)
        log?.appChanged()
        readInstalledApps()
    }

    private func setProjectApp(_ app: String?) {
        guard app != projectApp else { return }
        projectApp = app
        filterChanged()
    }

    var filter: AndroidLogFilter {
        let package: String? = switch scope {
        case .project: projectApp
        case .everything: nil
        case .app(let name): name
        }
        return AndroidLogFilter(package: package, level: level, search: search.text)
    }

    func show(_ next: Scope, level: AndroidLogLine.Level? = nil) {
        scope = next
        if let level { self.level = level }
        filterChanged()
    }

    private func filterChanged() {
        log?.setFilter(filter)
        showFilter()
    }

    private func showFilter() {
        appPill.title = filter.package ?? L("All Apps")
        appPill.isActive = device?.state == .ready
        levelPill.title = level == .verbose ? L("All Levels") : level.title + (level == .fatal ? "" : L(" and Above"))
        list.highlight = AndroidLogFilter.Query(search.text).phrase
        showMessage()
        setNeedsLayout()
    }

    private func readInstalledApps() {
        guard let sdk, let device, device.state == .ready else { return }
        DispatchQueue.global(qos: .userInitiated).async { [inbox, wake] in
            inbox.post(.apps(device.id, AndroidLog.installedApps(sdk: sdk, deviceID: device.id)))
            wake()
        }
    }

    // MARK: - Log

    private func sync() {
        showFilter()
        if isShown, log == nil, let sdk, let device, device.state == .ready {
            failure = nil
            let log = AndroidLog(sdk: sdk, deviceID: device.id, filter: filter, wake: wake)
            self.log = log
            log.start()
            readInstalledApps()
        }
        log?.setPaused(!isShown)
    }

    private func stop() {
        log?.stop()
        log = nil
        isAppMissing = false
        failure = nil
        list.replace(with: [])
        showMessage()
    }

    func shutdown() {
        isShown = false
        stop()
    }

    /// Takes what background threads reported; called on every frame of the window.
    func tick() {
        for event in inbox.take() {
            switch event {
            case .projectApp(let config, let app): if config == configuration { setProjectApp(app) }
            case .apps(let id, let apps): if id == device?.id { installed = apps }
            }
        }
        guard let update = log?.take() else { return }
        if update.isFresh {
            list.replace(with: update.lines)
            isAppMissing = update.isAppMissing
        } else {
            list.append(update.lines)
        }
        // The lines stay readable after the device is gone.
        if let text = update.failure { failure = text }
        showMessage()
    }

    private func showMessage() {
        let text: String
        if !list.lines.isEmpty { text = "" }
        else if sdk == nil { text = L("Android SDK not found. Set its folder in Settings → SDKs.") }
        else if let failure { text = failure }
        else if device?.state != .ready { text = device.map { L("\($0.title) is not running") } ?? L("No device") }
        else if isAppMissing, let app = filter.package { text = L("\(app) is not installed on \(device?.title ?? "the device") yet") }
        else if !search.text.isEmpty || level != .verbose { text = L("No line matches the filter") }
        else { text = L("No lines yet") }
        guard text != message.string else { return }
        message.string = text
        setNeedsLayout()
    }

    // MARK: - Menus

    private func presentApps() {
        func item(_ title: String, _ scope: Scope, _ note: String = "") -> DropdownMenuOverlay.Item {
            .action(icon: self.scope == scope ? .check : nil, title: title, shortcut: note) { [weak self] in self?.show(scope) }
        }
        var items: [DropdownMenuOverlay.Item] = []
        if let projectApp { items.append(item(projectApp, .project, L("This project"))) }
        let everything: Scope = projectApp == nil && scope == .project ? .project : .everything
        items.append(item(L("All Apps"), everything, L("With Android's own lines")))
        let others = installed.filter { $0 != projectApp }
        if !others.isEmpty { items.append(.separator) }
        items += others.map { item($0, .app($0)) }
        onMenu(CGPoint(x: appPill.absoluteFrame.minX, y: appPill.absoluteFrame.maxY + 2), items)
        readInstalledApps()
    }

    private func presentLevels() {
        let items = AndroidLogLine.Level.allCases.map { level in
            DropdownMenuOverlay.Item.action(icon: level == self.level ? .check : nil, title: level == .verbose ? L("All Levels") : level.title) { [weak self] in
                guard let self else { return }
                self.show(self.scope, level: level)
            }
        }
        onMenu(CGPoint(x: levelPill.absoluteFrame.minX, y: levelPill.absoluteFrame.maxY + 2), items)
    }

    private func presentLineMenu(at point: CGPoint) {
        guard let line = list.selectedLines.first else { return }
        func add(_ word: String) {
            search.text = search.text.isEmpty ? word : search.text + " " + word
            filterChanged()
        }
        // A tag is one word of the search, so only its first word can be used.
        let tag = line.tag.split(separator: " ").first.map(String.init) ?? ""
        var items: [DropdownMenuOverlay.Item] = [
            .action(title: L("Copy"), shortcut: ShortcutText.copy) { [weak self] in self?.list.copySelection() }
        ]
        if !tag.isEmpty {
            items.append(.separator)
            items.append(.action(title: L("Show Only \(tag)")) { add("tag:" + tag) })
            items.append(.action(title: L("Hide \(tag)")) { add("-" + tag) })
        }
        onMenu(point, items)
    }

    private enum ShortcutText {
        #if os(macOS)
        static let copy = "⌘C"
        #else
        static let copy = "Ctrl+C"
        #endif
    }

    // MARK: - Layout

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let width = bounds.width, header: CGFloat = 36
        let titleWidth = ceil(title.layoutSize(CGSize(width: 100, height: header)).width)
        title.frame = CGRect(x: 12, y: 0, width: titleWidth, height: header)
        var right = width - 8
        for button in [collapseButton, clearButton, endButton] {
            right -= 24
            button.frame = CGRect(x: right, y: 6, width: 24, height: 24)
            right -= 4
        }
        var x = 12 + titleWidth + 10
        // The search keeps some room; long package names give way first.
        let room = max(0, right - x - 140)
        let levelWidth = min(levelPill.sizeThatFits(bounds.size).width, room / 2)
        let appWidth = min(appPill.sizeThatFits(bounds.size).width, room - levelWidth)
        appPill.frame = CGRect(x: x, y: 4, width: appWidth, height: 28)
        x += appWidth + 4
        levelPill.frame = CGRect(x: x, y: 4, width: levelWidth, height: 28)
        x += levelWidth + 6
        search.frame = CGRect(x: x, y: 5, width: max(0, right - x - 4), height: 26)
        divider.frame = CGRect(x: 0, y: header - 1, width: width, height: 1)
        list.frame = CGRect(x: 0, y: header, width: width, height: max(0, bounds.height - header - 4))
        let textWidth = max(0, width - 40)
        message.frame = message.string.isEmpty ? .zero
            : CGRect(x: 20, y: header + 20, width: textWidth, height: message.layoutSize(CGSize(width: textWidth, height: 80)).height)
        for child in children { child.layout() }
    }
}

/// The lines. A click selects one, Shift or a drag selects more, the wheel also scrolls sideways.
final class LogcatList: Widget, KeyInputReceiver {
    var onFollowChange: (Bool) -> Void = { _ in }
    var onMenu: (CGPoint) -> Void = { _ in }
    /// Lowercased text to mark in the lines.
    var highlight = "" { didSet { if highlight != oldValue { reload() } } }
    private(set) var lines: [AndroidLogLine] = []

    private let renderer: TextRenderer
    private let list: VirtualListWidget
    /// Takes the pointer for the rows below it; the scroll bar stays free.
    private let detail: Label
    private let detailBackground = RectangleWidget()
    private var anchor: Int?
    private var selection: ClosedRange<Int>?
    private var isDragging = false
    /// New lines are followed until the user scrolls up.
    private(set) var isFollowing = true { didSet { if isFollowing != oldValue { onFollowChange(isFollowing) } } }
    private var isMovingToEnd = false
    /// How far the messages are scrolled sideways, in characters.
    private var column: CGFloat = 0
    static let rowHeight: CGFloat = 19
    static let fontSize: Float = 12

    init(renderer: TextRenderer) {
        self.renderer = renderer
        list = VirtualListWidget(itemCount: 0, rowHeight: Self.rowHeight, rowSpacing: 0) { _ in Widget() }
        detail = Label(renderer, "", size: Self.fontSize)
        detail.wrapsContent = true
        super.init()
        clipsToBounds = true
        accessibilityLabel = L("Logcat Lines")
        detail.isHitTestVisible = false
        detailBackground.isHitTestVisible = false
        for widget in [list, detailBackground, detail] as [Widget] { addChild(widget) }
        list.onContentOffsetChange = { [weak self] _ in
            guard let self, !self.isMovingToEnd else { return }
            self.isFollowing = self.isAtEnd
        }
    }

    var selectedLines: [AndroidLogLine] { selection.map { Array(lines[$0]) } ?? [] }

    func replace(with new: [AndroidLogLine]) {
        lines = new
        selection = nil
        anchor = nil
        column = 0
        isFollowing = true
        reload()
    }

    func append(_ new: [AndroidLogLine]) {
        guard !new.isEmpty else { return }
        lines += new
        let excess = lines.count - AndroidLog.limit
        if excess > AndroidLog.limit / 10 {
            lines.removeFirst(excess)
            selection = selection.flatMap { $0.lowerBound >= excess ? ($0.lowerBound - excess)...($0.upperBound - excess) : nil }
            anchor = selection?.lowerBound
            // What is being read stays in place.
            if !isFollowing {
                list.contentOffset = CGPoint(x: 0, y: max(0, list.contentOffset.y - CGFloat(excess) * Self.rowHeight))
            }
        }
        reload()
    }

    func scrollToEnd() {
        isFollowing = true
        reload()
    }

    private var isAtEnd: Bool {
        list.contentOffset.y >= CGFloat(lines.count) * Self.rowHeight - list.bounds.height - Self.rowHeight / 2
    }

    private func reload() {
        let lines = lines, selection = selection, highlight = highlight, column = Int(column)
        // Rows take the pointer nowhere: this widget does.
        list.reloadData(itemCount: lines.count) { [renderer] index in
            guard lines.indices.contains(index) else { return Widget() }
            return LogcatRow(renderer: renderer, line: lines[index], isSelected: selection?.contains(index) == true, highlight: highlight, column: column)
        }
        if isFollowing, !lines.isEmpty {
            isMovingToEnd = true
            list.layout()
            list.scrollToRow(lines.count - 1, margin: 0)
            isMovingToEnd = false
        }
        showDetail()
        setNeedsLayout()
    }

    /// A single selected line that does not fit is shown whole below the list.
    private func showDetail() {
        let line = selection.flatMap { $0.count == 1 ? lines[$0.lowerBound] : nil }
        let fits = line.map { CGFloat($0.message.count) * cellWidth <= bounds.width - LogcatRow.messageX(cellWidth) - 16 } ?? true
        let text = fits ? "" : String(line!.message.prefix(2000))
        if detail.string != text { detail.string = text }
    }

    private var cellWidth: CGFloat { LogcatRow.cellWidth(renderer) }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        reload()
    }

    override func layoutSubviews() {
        showDetail()
        var height: CGFloat = 0
        if !detail.string.isEmpty {
            height = min(bounds.height / 2, detail.layoutSize(CGSize(width: max(0, bounds.width - 24), height: 400)).height + 12)
        }
        let old = list.frame
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - height))
        detailBackground.color = ChillPalette.of(theme).islandAlt
        detailBackground.frame = CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        detail.frame = height > 0 ? CGRect(x: 12, y: bounds.height - height + 6, width: max(0, bounds.width - 24), height: height - 12) : .zero
        list.layout()
        if isFollowing, !lines.isEmpty, old.size != list.frame.size {
            isMovingToEnd = true
            list.scrollToRow(lines.count - 1, margin: 0)
            isMovingToEnd = false
        }
        for child in children { child.layout() }
    }

    // MARK: - Pointer

    private static let scrollBar: CGFloat = 12

    override func hitTest(_ point: CGPoint) -> Widget? {
        guard frame.contains(point) else { return nil }
        return point.x - frame.minX > bounds.width - Self.scrollBar ? super.hitTest(point) : self
    }

    private func index(at point: CGPoint) -> Int? {
        guard !lines.isEmpty else { return nil }
        return min(lines.count - 1, max(0, Int((point.y + list.contentOffset.y) / Self.rowHeight)))
    }

    override var preventsScrollSteal: Bool { true }

    override func pointerDown(_ event: PointerEvent) -> Bool {
        resolvedInputHandler?.becomeFirstResponder(self)
        guard event.position.y < list.frame.maxY, let index = index(at: event.position) else { return true }
        if event.button == .secondary {
            if selection?.contains(index) != true { select(index...index, anchor: index) }
            onMenu(CGPoint(x: absoluteFrame.minX + event.position.x, y: absoluteFrame.minY + event.position.y))
        } else if event.modifiers.contains(.shift), let anchor {
            select(min(anchor, index)...max(anchor, index), anchor: anchor)
            isDragging = true
        } else {
            select(index...index, anchor: index)
            isDragging = true
        }
        return true
    }

    override func pointerMoved(_ event: PointerEvent) -> Bool {
        guard isDragging, let anchor, let index = index(at: event.position) else { return true }
        let next = min(anchor, index)...max(anchor, index)
        if next != selection { select(next, anchor: anchor) }
        return true
    }

    override func pointerUp(_ event: PointerEvent) -> Bool { isDragging = false; return true }
    override func touchCancelled() { isDragging = false }

    func select(_ range: ClosedRange<Int>?, anchor: Int? = nil) {
        // Reading a line ends following; otherwise it would run away.
        if range != nil { isFollowing = false }
        selection = range
        self.anchor = anchor
        reload()
    }

    override func scroll(by delta: CGPoint) -> Bool {
        if abs(delta.x) > abs(delta.y) {
            let shown = max(0, Int(list.contentOffset.y / Self.rowHeight))
            let rows = lines[min(shown, lines.count)..<min(lines.count, shown + Int(bounds.height / Self.rowHeight) + 1)]
            let longest = CGFloat(rows.map(\.message.count).max() ?? 0)
            let room = (bounds.width - LogcatRow.messageX(cellWidth) - 24) / cellWidth
            let next = min(max(0, longest - room), max(0, column + delta.x / cellWidth))
            if next != column {
                column = next
                reload()
            }
            return true
        }
        return list.scroll(by: delta)
    }

    override func scroll(by delta: CGPoint, modifiers: KeyModifiers) -> Bool {
        modifiers == .shift && delta.x == 0 ? scroll(by: CGPoint(x: delta.y, y: 0)) : scroll(by: delta)
    }

    // MARK: - Keyboard

    var isMultiline: Bool { true }
    func didBecomeFirstResponder() {}
    func didResignFirstResponder() {}

    func copySelection() {
        guard !selectedLines.isEmpty else { return }
        resolvedInputHandler?.platform.clipboardString = selectedLines.map(\.text).joined(separator: "\n")
    }

    func handleKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down else { return false }
        if event.modifiers.contains(.primary) {
            switch event.physicalKey {
            case .character("c"): copySelection()
            case .character("a"): if !lines.isEmpty { select(0...(lines.count - 1), anchor: 0) }
            default: return false
            }
            return true
        }
        switch event.key {
        case .up: move(by: -1, extending: event.modifiers.contains(.shift))
        case .down: move(by: 1, extending: event.modifiers.contains(.shift))
        case .end: scrollToEnd()
        default: return false
        }
        return true
    }

    private func move(by step: Int, extending: Bool) {
        guard let selection, let anchor else { return }
        let edge = selection.lowerBound < anchor ? selection.lowerBound : selection.upperBound
        let next = min(lines.count - 1, max(0, edge + step))
        select(extending ? min(anchor, next)...max(anchor, next) : next...next, anchor: extending ? anchor : next)
        list.scrollToRow(next, margin: 0)
    }

    func insertCharacter(_ char: Character) {}
    func deleteBackward() {}
    func moveCursor(by delta: Int) {}
    func moveCursorUp() {}
    func moveCursorDown() {}
    func submit() {}
}

private final class LogcatRow: Widget {
    static let tagColumns = 24
    static func cellWidth(_ renderer: TextRenderer) -> CGFloat {
        CGFloat(renderer.measure("M").width) * CGFloat(LogcatList.fontSize / Float(renderer.pointSize))
    }
    /// Time, level and tag come first.
    static func messageX(_ cell: CGFloat) -> CGFloat { 12 + cell * CGFloat(12 + 2 + 2 + tagColumns + 1) }

    private let renderer: TextRenderer
    private let line: AndroidLogLine
    private let isSelected: Bool
    private let highlight: String
    private let column: Int

    init(renderer: TextRenderer, line: AndroidLogLine, isSelected: Bool, highlight: String, column: Int) {
        self.renderer = renderer
        self.line = line
        self.isSelected = isSelected
        self.highlight = highlight
        self.column = column
        super.init()
        isHitTestVisible = false
        clipsToBounds = true
    }

    private func fill(_ color: SIMD4<Float>, _ frame: CGRect, radius: Float = 0) {
        let rectangle = RectangleWidget()
        rectangle.color = color
        rectangle.cornerRadius = radius
        rectangle.frame = frame
        addChild(rectangle)
    }

    /// Marks what the search found in `string`, which is drawn at `x`.
    private func mark(_ string: Substring, x: CGFloat, _ palette: ChillPalette) {
        guard !highlight.isEmpty else { return }
        let cell = Self.cellWidth(renderer)
        var from = string.startIndex
        while let match = string.range(of: highlight, options: .caseInsensitive, range: from..<string.endIndex), !match.isEmpty {
            fill(palette.textSelection, CGRect(x: x + cell * CGFloat(string.distance(from: string.startIndex, to: match.lowerBound)), y: 1,
                                               width: cell * CGFloat(string.distance(from: match.lowerBound, to: match.upperBound)), height: bounds.height - 2), radius: 2)
            from = match.upperBound
        }
    }

    private func text(_ string: String, _ color: SIMD4<Float>, x: CGFloat) {
        guard !string.isEmpty else { return }
        let label = TextWidget(textRenderer: renderer)
        label.fontSize = LogcatList.fontSize
        label.string = string
        label.color = color
        let size = label.layoutSize(CGSize(width: CGFloat.greatestFiniteMagnitude, height: bounds.height))
        label.frame = CGRect(x: x, y: ((bounds.height - size.height) / 2).rounded(), width: size.width + 1, height: size.height)
        addChild(label)
        label.layout()
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme), cell = Self.cellWidth(renderer)
        removeAllChildren()
        if isSelected { fill(palette.selectionActive, bounds) }
        let levelColor = switch line.level {
        case .verbose, .debug: palette.textMuted
        case .info: palette.success
        case .warning: palette.warning
        case .error, .fatal: palette.danger
        }
        var x: CGFloat = 12
        // The date is the same for nearly every line.
        text(String(line.time.split(separator: " ").last ?? ""), palette.textMuted, x: x)
        x += cell * 14
        text(line.level.letter, levelColor, x: x)
        x += cell * 2
        let tag = line.tag.count > Self.tagColumns ? line.tag.prefix(Self.tagColumns - 1) + "…" : line.tag[...]
        mark(tag, x: x, palette)
        text(String(tag), palette.textSecondary, x: x)

        let start = Self.messageX(cell)
        let columns = max(0, Int((bounds.width - start) / cell)) + 1
        let shown = line.message.replacingOccurrences(of: "\t", with: "    ").dropFirst(column).prefix(columns)
        mark(shown, x: start, palette)
        let color = line.level >= .error ? palette.danger : line.level == .warning ? palette.warning : line.level <= .debug ? palette.textSecondary : palette.text
        text(String(shown), color, x: start)
    }
}
