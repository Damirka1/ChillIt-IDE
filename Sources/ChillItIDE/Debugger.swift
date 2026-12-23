import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// Owns the debug session; adapter events reach the main thread through `drain()`.
@MainActor
final class DebugController {
    enum Event {
        case started
        case stopped(thread: Int, reason: String)
        case continued
        case output(String)
        case launched(app: String, device: String)
        case ended(String)
        case frames([DebugStackFrame])
        case variables(parent: Int?, [DebugVariable])
    }

    private final class Inbox: Sendable {
        let events = Mutex<[(UUID, SendableEvent)]>([])
    }

    private enum SendableEvent: Sendable {
        case started, continued
        case process(UInt32)
        case stopped(Int, String)
        case output(String)
        case launched(String, String)
        case ended(String)
        case frames([DebugStackFrame])
        case variables(Int?, [DebugVariable])
        case callback(@MainActor @Sendable () -> Void)
    }

    private let wake: @Sendable () -> Void
    private let inbox = Inbox()
    /// Set from the background thread that starts the adapter. (No `Task { @MainActor }`:
    /// the Win32 message loop does not run the main actor's queue.)
    private let sessionBox = SessionBox()
    private var session: DebugSession? { sessionBox.state.withLock { $0.session } }
    private(set) var stoppedThread: Int?
    private(set) var isActive = false
    private(set) var processID: UInt32?
    var currentFrameID: Int?
    var lastFrameVariables: [DebugVariable] = []
    var capabilities: DebugCapabilities { session?.capabilities ?? DebugCapabilities() }

    private final class SessionBox: Sendable {
        let state = Mutex((id: UUID(), session: Optional<DebugSession>.none))
    }

    init(wake: @escaping @Sendable () -> Void) {
        self.wake = wake
    }

    /// Starts debugging; `prepare` runs first off the main thread (e.g. a build) and returns the launch.
    static let exceptionsKey = "debugExceptions"
    var exceptions = DebugExceptions(rawValue: UserDefaults.standard.string(forKey: exceptionsKey) ?? "") ?? .uncaught {
        didSet {
            Preferences.set(exceptions.rawValue, forKey: Self.exceptionsKey)
            session?.stopAtExceptions(exceptions)
        }
    }

    func start(breakpoints: [(URL, [SourceBreakpoint])],
               prepare: @escaping @Sendable () throws -> DebugLaunch) {
        stop()
        isActive = true
        let id = sessionBox.state.withLock { $0.id }
        let inbox = self.inbox
        let wake = self.wake
        let sessionBox = self.sessionBox, exceptions = self.exceptions
        DispatchQueue.global().async {
            do {
                let launch = try prepare()
                let session = DebugSession(launch: launch)
                session.onEvent = { event in
                    let mapped: SendableEvent? = switch event {
                    case .initialized: .started
                    case .process(let id): .process(id)
                    case .launched(let app, let device): .launched(app, device)
                    case .stopped(let thread, let reason, let description): .stopped(thread, description ?? reason)
                    case .continued: .continued
                    case .output(_, let text): .output(text)
                    case .terminated: .ended(L("Debug session ended"))
                    case .exited(let code): .output(L("\nProcess finished with exit code \(code)\n"))
                    case .failed(let message): .ended(message)
                    case .breakpointsVerified: nil
                    }
                    if let mapped {
                        inbox.events.withLock { $0.append((id, mapped)) }
                        wake()
                    }
                }
                session.stopAtExceptions(exceptions, send: false)
                for (url, items) in breakpoints { session.setBreakpoints(url, items, send: false) }
                let current = sessionBox.state.withLock { state -> Bool in
                    guard state.id == id else { return false }
                    state.session = session
                    return true
                }
                if current { try session.start() }
            } catch {
                inbox.events.withLock { $0.append((id, .ended(error.localizedDescription))) }
                wake()
            }
        }
    }

    func stop() {
        let session = sessionBox.state.withLock { state in
            let previous = state.session
            state = (UUID(), nil)
            return previous
        }
        session?.stop()
        stoppedThread = nil
        processID = nil
        isActive = false
    }

    func setBreakpoints(_ url: URL, _ items: [SourceBreakpoint]) {
        session?.setBreakpoints(url, items)
    }

    func resume() { if let t = stoppedThread { session?.resume(thread: t); stoppedThread = nil } }
    func stepOver() { if let t = stoppedThread { session?.stepOver(thread: t) } }
    func stepInto() { if let t = stoppedThread { session?.stepInto(thread: t) } }
    func stepOut() { if let t = stoppedThread { session?.stepOut(thread: t) } }

    func loadFrames() {
        guard let thread = stoppedThread else { return }
        let id = sessionBox.state.withLock { $0.id }
        session?.stackTrace(thread: thread) { [inbox, wake] frames in
            inbox.events.withLock { $0.append((id, .frames(frames))) }
            wake()
        }
    }

    func loadVariables(frame: Int) {
        currentFrameID = frame
        let id = sessionBox.state.withLock { $0.id }
        session?.variables(frame: frame) { [inbox, wake] items in
            inbox.events.withLock { $0.append((id, .variables(nil, items))) }
            wake()
        }
    }

    func loadChildren(of reference: Int) {
        let id = sessionBox.state.withLock { $0.id }
        session?.children(of: reference) { [inbox, wake] items in
            inbox.events.withLock { $0.append((id, .variables(reference, items))) }
            wake()
        }
    }

    func loadChildrenSlice(
        of reference: Int,
        filter: String? = nil,
        start: Int? = nil,
        count: Int? = nil,
        completion: @escaping @MainActor @Sendable ([DebugVariable]) -> Void
    ) {
        let id = sessionBox.state.withLock { $0.id }
        session?.children(of: reference, filter: filter, start: start, count: count) { [inbox, wake] items in
            inbox.events.withLock {
                $0.append((id, .callback { completion(items) }))
            }
            wake()
        }
    }

    func evaluateDetailed(
        _ expression: String,
        frame: Int? = nil,
        context: String = "hover",
        completion: @escaping @MainActor @Sendable (Result<DebugEvaluation, any Error>) -> Void
    ) {
        let id = sessionBox.state.withLock { $0.id }
        let targetFrame = frame ?? currentFrameID
        guard let session else {
            completion(.failure(DebugPreparation.Failure(L("No active debug session"))))
            return
        }
        session.evaluateDetailed(expression, frame: targetFrame, context: context) { [inbox, wake] result in
            inbox.events.withLock {
                $0.append((id, .callback { completion(result) }))
            }
            wake()
        }
    }

    func setVariable(
        parentReference: Int,
        name: String,
        value: String,
        completion: @escaping @MainActor @Sendable (Result<String, any Error>) -> Void
    ) {
        let id = sessionBox.state.withLock { $0.id }
        guard let session else { return }
        session.setVariable(parentReference: parentReference, name: name, value: value) { [inbox, wake] result in
            inbox.events.withLock {
                $0.append((id, .callback { completion(result) }))
            }
            wake()
        }
    }

    func setExpression(
        _ expression: String,
        value: String,
        frame: Int? = nil,
        completion: @escaping @MainActor @Sendable (Result<String, any Error>) -> Void
    ) {
        let id = sessionBox.state.withLock { $0.id }
        let targetFrame = frame ?? currentFrameID
        guard let session else { return }
        session.setExpression(expression, value: value, frame: targetFrame) { [inbox, wake] result in
            inbox.events.withLock {
                $0.append((id, .callback { completion(result) }))
            }
            wake()
        }
    }

    func drain() -> [Event] {
        let events = inbox.events.withLock { queue -> [(UUID, SendableEvent)] in
            defer { queue.removeAll() }
            return queue
        }
        return events.compactMap { id, event -> Event? in
            guard sessionBox.state.withLock({ $0.id == id }) else { return nil }
            switch event {
            case .started: return .started
            case .process(let pid):
                processID = pid
                return nil
            case .continued:
                stoppedThread = nil
                return .continued
            case .stopped(let thread, let reason):
                stoppedThread = thread
                return .stopped(thread: thread, reason: reason)
            case .output(let text): return .output(text)
            case .launched(let app, let device): return .launched(app: app, device: device)
            case .ended(let message):
                stop()
                return .ended(message)
            case .frames(let frames): return .frames(frames)
            case .variables(let parent, let items):
                if parent == nil { lastFrameVariables = items }
                return .variables(parent: parent, items)
            case .callback(let fn):
                fn()
                return nil
            }
        }
    }
}

/// The Debug tool window: controls, call stack, variables and the debug console.
final class DebugPane: Widget {
    let console: TerminalView
    let variables: TreeViewWidget
    var onResume: () -> Void = {}
    var onStepOver: () -> Void = {}
    var onStepInto: () -> Void = {}
    var onStepOut: () -> Void = {}
    var onStop: () -> Void = {}
    /// Where the debugger stops at exceptions: the menu opens at this point.
    var onExceptions: (CGPoint) -> Void = { _ in }
    private let exceptionsButton: IconButton
    var onCollapse: () -> Void = {}
    var onSelectFrame: (DebugStackFrame) -> Void = { _ in }
    var onExpandVariable: (Int) -> Void = { _ in }
    var onWatchAdded: (String) -> Void = { _ in }
    var title: String = L("Debug") { didSet { titleLabel.string = title; setNeedsLayout() } }
    var isPaused = false { didSet { updateButtons() } }
    var isActive = false { didSet { updateButtons() } }

    private struct WatchEntry {
        let expression: String
        var value: String
        var type: String?
        var changed: Bool
    }

    private let renderer: TextRenderer
    private let titleLabel: Label
    private let buttons: [IconButton]
    private let collapseButton: IconButton
    private let framesTitle: Label
    private let variablesTitle: Label
    private let watchesTitle: Label
    private let consoleTitle: Label
    private let framesList: VirtualListWidget
    private let watchesList: VirtualListWidget
    private let watchField: TextField
    private let addWatchButton: IconButton
    private let dividers = [Surface(.divider), Surface(.divider), Surface(.divider), Surface(.divider)]
    private var frames: [DebugStackFrame] = []
    private var selectedFrame = 0
    /// Variable children by reference, for the lazily expanded tree.
    private var childrenByReference: [Int: [DebugVariable]] = [:]
    private var rootVariables: [DebugVariable] = []
    private var watches: [WatchEntry] = []

    init(renderer: TextRenderer) {
        self.renderer = renderer
        console = TerminalView(renderer: renderer)
        variables = TreeViewWidget(textRenderer: FontRegistry.shared.renderer(for: .mono) ?? renderer, rowHeight: 22)
        titleLabel = Label(renderer, L("Debug"), size: 13, role: .primary)
        framesTitle = Label(renderer, L("Frames"), size: 11, role: .muted)
        variablesTitle = Label(renderer, L("Variables"), size: 11, role: .muted)
        watchesTitle = Label(renderer, L("Watches"), size: 11, role: .muted)
        consoleTitle = Label(renderer, L("Console"), size: 11, role: .muted)
        framesList = VirtualListWidget(itemCount: 0, rowHeight: 22, rowSpacing: 0) { _ in Widget() }
        watchesList = VirtualListWidget(itemCount: 0, rowHeight: 22, rowSpacing: 0) { _ in Widget() }
        watchField = TextField(textRenderer: renderer, placeholder: L("Add watch expression…"))
        addWatchButton = IconButton(.plus, side: 20, iconSize: 11, accessibility: L("Add Watch")) {}
        buttons = [
            IconButton(.play, glyph: "resume", side: 24, iconSize: 14, accessibility: L("Resume (F9)")) {},
            IconButton(.arrowDown, glyph: "step-over", side: 24, iconSize: 14, accessibility: L("Step Over (F8)")) {},
            IconButton(.arrowDown, glyph: "step-into", side: 24, iconSize: 14, accessibility: L("Step Into (F7)")) {},
            IconButton(.arrowUp, glyph: "step-out", side: 24, iconSize: 14, accessibility: L("Step Out (Shift+F8)")) {},
            IconButton(.stop, glyph: "stop", side: 24, iconSize: 14, accessibility: L("Stop")) {}
        ]
        collapseButton = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide Debug")) {}
        exceptionsButton = IconButton(.warning, glyph: "breakpoint-exception", side: 24, iconSize: 14, accessibility: L("Stop at Exceptions")) {}
        super.init()
        clipsToBounds = true
        for w in [titleLabel, framesTitle, variablesTitle, watchesTitle, consoleTitle] as [Widget] { w.isHitTestVisible = false }
        for w in [titleLabel, framesTitle, variablesTitle, watchesTitle, consoleTitle,
                  framesList, variables, watchField, addWatchButton, watchesList, console, collapseButton] as [Widget] {
            addChild(w)
        }
        for d in dividers { addChild(d) }
        for b in buttons { addChild(b) }
        addChild(exceptionsButton)
        exceptionsButton.onPress = { [weak self] in
            guard let self else { return }
            let frame = exceptionsButton.absoluteFrame
            onExceptions(CGPoint(x: frame.minX, y: frame.maxY + 4))
        }
        buttons[0].onPress = { [weak self] in self?.onResume() }
        buttons[1].onPress = { [weak self] in self?.onStepOver() }
        buttons[2].onPress = { [weak self] in self?.onStepInto() }
        buttons[3].onPress = { [weak self] in self?.onStepOut() }
        buttons[4].onPress = { [weak self] in self?.onStop() }
        collapseButton.onPress = { [weak self] in self?.onCollapse() }
        watchField.onSubmit = { [weak self] text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            self.watchField.text = ""
            self.addWatch(trimmed)
        }
        addWatchButton.onPress = { [weak self] in
            guard let self else { return }
            let trimmed = self.watchField.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            self.watchField.text = ""
            self.addWatch(trimmed)
        }
        variables.indentPerLevel = 16
        variables.onExpansionChange = { [weak self] id, expanded in
            guard let self, expanded, let reference = id.base as? Int, reference > 0,
                  self.childrenByReference[reference] == nil else { return }
            self.onExpandVariable(reference)
        }
        updateButtons()
    }

    private func updateButtons() {
        for (index, button) in buttons.enumerated() {
            button.isEnabled = index == 4 ? isActive : (isActive && isPaused)
        }
    }

    func setFrames(_ frames: [DebugStackFrame]) {
        self.frames = frames
        selectedFrame = 0
        reloadFrames()
    }

    private func reloadFrames() {
        framesList.reloadData(itemCount: frames.count) { [weak self] index in
            guard let self, self.frames.indices.contains(index) else { return Widget() }
            let frame = self.frames[index]
            let place = frame.url.map { "\($0.lastPathComponent):\(frame.line + 1)" } ?? ""
            return DebugListRow(renderer: self.renderer, title: frame.name, detail: place,
                                isSelected: index == self.selectedFrame) { [weak self] in
                guard let self else { return }
                self.selectedFrame = index
                self.reloadFrames()
                self.onSelectFrame(frame)
            }
        }
    }

    /// Root variables (parent nil) or the children of an expanded variable.
    func setVariables(_ items: [DebugVariable], parent: Int?) {
        if let parent {
            childrenByReference[parent] = items
        } else {
            rootVariables = items
            childrenByReference = [:]
            variables.expandedIDs = []
        }
        variables.nodes = nodes(for: rootVariables, path: "")
    }

    private func nodes(for items: [DebugVariable], path: String) -> [TreeViewWidget.Node] {
        items.map { item in
            let typed = item.type.map { "\(item.name): \($0)" } ?? item.name
            let title = item.value.isEmpty ? typed : "\(typed) = \(item.value)"
            let children = item.reference > 0 ? nodes(for: childrenByReference[item.reference] ?? [], path: path + "/" + item.name) : []
            // Expandable nodes use the reference as id so expansion can load children.
            let id: AnyHashable = item.reference > 0 ? AnyHashable(item.reference) : AnyHashable(path + "/" + item.name)
            return .init(id: id, title: title, isExpandable: item.reference > 0, isExpandedByDefault: false, children: children)
        }
    }

    func addWatch(_ expression: String) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !watches.contains(where: { $0.expression == trimmed }) {
            watches.append(WatchEntry(expression: trimmed, value: "…", type: nil, changed: false))
            reloadWatches()
        }
        onWatchAdded(trimmed)
    }

    @MainActor
    func refreshWatches(using controller: DebugController) {
        guard controller.stoppedThread != nil else {
            for i in watches.indices { watches[i].changed = false }
            reloadWatches()
            return
        }
        let exprs = watches.map(\.expression)
        for expr in exprs {
            controller.evaluateDetailed(expr, context: "watch") { [weak self] result in
                guard let self, let idx = self.watches.firstIndex(where: { $0.expression == expr }) else { return }
                let prev = self.watches[idx].value
                switch result {
                case .success(let eval):
                    self.watches[idx].changed = prev != "…" && prev != eval.result
                    self.watches[idx].value = eval.result
                    self.watches[idx].type = eval.type
                case .failure(let error):
                    self.watches[idx].changed = false
                    self.watches[idx].value = "<\(error.localizedDescription)>"
                    self.watches[idx].type = nil
                }
                self.reloadWatches()
            }
        }
    }

    private func reloadWatches() {
        watchesList.reloadData(itemCount: watches.count) { [weak self] index in
            guard let self, self.watches.indices.contains(index) else { return Widget() }
            let entry = self.watches[index]
            let detail = entry.type.map { "(\($0)) = \(entry.value)" } ?? "= \(entry.value)"
            return DebugWatchRow(
                renderer: self.renderer,
                expression: entry.expression,
                detail: detail,
                changed: entry.changed
            ) { [weak self] in
                guard let self, let idx = self.watches.firstIndex(where: { $0.expression == entry.expression }) else { return }
                self.watches.remove(at: idx)
                self.reloadWatches()
            }
        }
    }

    func clearState() {
        frames = []
        reloadFrames()
        setVariables([], parent: nil)
        for i in watches.indices {
            watches[i].value = "—"
            watches[i].changed = false
        }
        reloadWatches()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let header: CGFloat = 36
        let titleSize = titleLabel.layoutSize(CGSize(width: 260, height: header))
        titleLabel.frame = CGRect(x: 12, y: 0, width: titleSize.width, height: header)
        titleLabel.layout()
        var x = 12 + titleSize.width + 14
        for button in buttons {
            button.frame = CGRect(x: x, y: 6, width: 24, height: 24)
            button.layout()
            x += 28
        }
        exceptionsButton.frame = CGRect(x: x + 8, y: 6, width: 24, height: 24)
        exceptionsButton.layout()
        collapseButton.frame = CGRect(x: bounds.width - 32, y: 6, width: 24, height: 24)
        collapseButton.layout()

        let top = header + 1
        let height = max(0, bounds.height - top - 4)
        let framesWidth = (bounds.width * 0.25).rounded()
        let variablesWidth = (bounds.width * 0.35).rounded()
        let varsHeight = max(48, (height * 0.62).rounded())
        let watchTop = top + varsHeight
        dividers[0].frame = CGRect(x: 0, y: header, width: bounds.width, height: 1)
        dividers[1].frame = CGRect(x: framesWidth, y: top, width: 1, height: height)
        dividers[2].frame = CGRect(x: framesWidth + variablesWidth, y: top, width: 1, height: height)
        dividers[3].frame = CGRect(x: framesWidth + 1, y: watchTop, width: max(0, variablesWidth - 1), height: 1)
        for d in dividers { d.layout() }
        framesTitle.frame = CGRect(x: 12, y: top + 4, width: framesWidth - 16, height: 18)
        framesTitle.layout()
        framesList.frame = CGRect(x: 4, y: top + 24, width: framesWidth - 8, height: max(0, height - 24))
        framesList.layout()
        variablesTitle.frame = CGRect(x: framesWidth + 12, y: top + 4, width: variablesWidth - 16, height: 18)
        variablesTitle.layout()
        variables.frame = CGRect(x: framesWidth + 4, y: top + 24, width: variablesWidth - 8, height: max(0, varsHeight - 26))
        variables.layout()

        watchesTitle.frame = CGRect(x: framesWidth + 12, y: watchTop + 4, width: 110, height: 18)
        watchesTitle.layout()
        watchField.frame = CGRect(x: framesWidth + 8, y: watchTop + 24, width: max(40, variablesWidth - 40), height: 22)
        watchField.layout()
        addWatchButton.frame = CGRect(x: framesWidth + variablesWidth - 28, y: watchTop + 25, width: 20, height: 20)
        addWatchButton.layout()
        watchesList.frame = CGRect(x: framesWidth + 4, y: watchTop + 48, width: variablesWidth - 8,
                                   height: max(0, height - varsHeight - 50))
        watchesList.layout()
        let consoleX = framesWidth + variablesWidth
        consoleTitle.frame = CGRect(x: consoleX + 12, y: top + 4, width: 120, height: 18)
        consoleTitle.layout()
        console.frame = CGRect(x: consoleX + 1, y: top + 22, width: max(0, bounds.width - consoleX - 1), height: max(0, height - 22))
        console.layout()
    }
}

private final class DebugListRow: Widget {
    private let onPress: () -> Void
    private let isSelected: Bool
    private let background = RectangleWidget()
    private let title: Label
    private let detail: Label

    init(renderer: TextRenderer, title: String, detail: String, isSelected: Bool, onPress: @escaping () -> Void) {
        self.onPress = onPress
        self.isSelected = isSelected
        self.title = Label(renderer, title, size: 12, role: .primary)
        self.detail = Label(renderer, detail, size: 11, role: .muted)
        super.init()
        cursor = .pointingHand
        for w in [background, self.title, self.detail] as [Widget] {
            w.isHitTestVisible = false
            addChild(w)
        }
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.cornerRadius = 4
        background.color = isSelected ? palette.selectionActive : .zero
        let size = title.layoutSize(CGSize(width: bounds.width * 0.6, height: bounds.height))
        title.frame = CGRect(x: 8, y: 0, width: min(size.width, bounds.width * 0.6), height: bounds.height)
        title.layout()
        let detailX = title.frame.maxX + 8
        detail.frame = CGRect(x: detailX, y: 0, width: max(0, bounds.width - detailX - 4), height: bounds.height)
        detail.layout()
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }
}


private final class DebugWatchRow: Widget {
    private let exprLabel: Label
    private let detailLabel: Label
    private let removeButton: IconButton

    init(renderer: TextRenderer, expression: String, detail: String, changed: Bool, onRemove: @escaping () -> Void) {
        let mono = FontRegistry.shared.renderer(for: .mono) ?? renderer
        self.exprLabel = Label(mono, expression, size: 11.5, role: .primary)
        self.detailLabel = Label(mono, detail, size: 11.5, role: changed ? .accent : .secondary)
        self.removeButton = IconButton(.close, side: 18, iconSize: 10, accessibility: L("Remove Watch"), onPress: onRemove)
        super.init()
        exprLabel.isHitTestVisible = false
        detailLabel.isHitTestVisible = false
        addChild(exprLabel)
        addChild(detailLabel)
        addChild(removeButton)
    }

    override func layoutSubviews() {
        let removeW: CGFloat = 20
        let exprSize = exprLabel.layoutSize(CGSize(width: bounds.width * 0.45, height: bounds.height))
        exprLabel.frame = CGRect(x: 6, y: 0, width: min(exprSize.width, bounds.width * 0.45), height: bounds.height)
        exprLabel.layout()
        let detailX = exprLabel.frame.maxX + 6
        let detailW = max(0, bounds.width - detailX - removeW - 4)
        detailLabel.frame = CGRect(x: detailX, y: 0, width: detailW, height: bounds.height)
        detailLabel.layout()
        removeButton.frame = CGRect(x: bounds.width - removeW - 2, y: ((bounds.height - 18) / 2).rounded(), width: 18, height: 18)
        removeButton.layout()
    }
}
