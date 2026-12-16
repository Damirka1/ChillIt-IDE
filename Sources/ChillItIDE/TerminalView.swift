import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// The terminal tool window: a shell in a pseudo console drawn with the code font.
final class TerminalView: Widget, KeyInputReceiver {
    /// Called from the reader thread when output is queued; the owner wakes the frame loop.
    var onOutputQueued: @Sendable () -> Void = {}

    private let renderer: TextRenderer
    private let screen = TerminalScreen(columns: 120, rows: 30)
    private var terminal: PseudoTerminal?
    private let inbox = TerminalInbox()
    private let list: VirtualListWidget
    private var directory: URL?
    private var isFocused = false
    private var hasExited = false
    var fontSize: Float = 13 {
        didSet {
            guard fontSize != oldValue else { return }
            lineHeight = (CGFloat(fontSize) * 1.54).rounded()
            setNeedsLayout()
            reload()
        }
    }
    private var lineHeight: CGFloat = 20
    /// Shell for interactive sessions; nil uses the system default. Applies from the next start.
    var shellCommandLine: String?
    /// The view follows new output until the user scrolls up.
    private var lastAutoScrollOffset: CGFloat = 0
    /// Set when the process should start once the view knows its size.
    private var pendingStart: (commandLine: String, directory: URL?)?
    /// nil: an interactive shell; otherwise a program the Run tool started.
    private var programCommandLine: String?
    /// Called on the main thread when the process ends, with its exit code.
    var onExit: (UInt32) -> Void = { _ in }
    /// Incremented per launch; output and exits of earlier processes are dropped.
    private var generation = 0
    /// Set by `stop()`, so the exit that follows reads as a stop rather than a failure.
    private var stopRequested = false
    /// `stop()` already printed "Process stopped by user".
    private var stopAnnounced = false

    var isRunning: Bool { terminal != nil && !hasExited }
    var processID: UInt32? { isRunning ? terminal?.processID : nil }
    var screenForOutput: TerminalScreen { screen }

    func refreshAfterOutput() {
        let follow = isFollowingOutput
        reload()
        if follow { scrollToBottom() }
    }

    func clear() {
        stop()
        screen.feed("\u{1B}[2J\u{1B}[3J\u{1B}[H")
        reload()
    }

    init(renderer: TextRenderer) {
        self.renderer = FontRegistry.shared.renderer(for: .mono) ?? renderer
        list = VirtualListWidget(itemCount: 0, rowHeight: 20, rowSpacing: 0) { _ in Widget() }
        super.init()
        cursor = .iBeam
        clipsToBounds = true
        accessibilityLabel = L("Terminal")
        addChild(list)
    }

    // MARK: - Shell

    /// Starts the shell in `directory` if it is not running yet.
    func startIfNeeded(in directory: URL?) {
        guard terminal == nil || hasExited else { return }
        programCommandLine = nil
        launch(shellCommandLine ?? PseudoTerminal.defaultShell(), in: directory)
    }

    /// Runs `commandLine` (the Run tool), replacing whatever ran before.
    func run(_ commandLine: String, in directory: URL?, clearing: Bool = true) {
        stop()
        programCommandLine = commandLine
        if clearing { screen.feed("\u{1B}[2J\u{1B}[3J\u{1B}[H") } else { screen.feed("\r\n") }
        screen.feed("\u{1B}[90m> \(commandLine)\u{1B}[0m\r\n")
        reload()
        launch(commandLine, in: directory)
    }

    private func launch(_ commandLine: String, in directory: URL?) {
        self.directory = directory
        // Start with the real console size so the program does not lay out for a default one.
        guard list.bounds.width > 0 else {
            pendingStart = (commandLine, directory)
            setNeedsLayout()
            return
        }
        generation += 1
        stopRequested = false
        stopAnnounced = false
        let launchGeneration = generation
        let terminal = PseudoTerminal()
        terminal.onOutput = { [inbox, onOutputQueued] data in
            inbox.chunks.withLock { $0.append((launchGeneration, data)) }
            onOutputQueued()
        }
        terminal.onExit = { [inbox, onOutputQueued] code in
            inbox.exitCode.withLock { $0 = (launchGeneration, code) }
            onOutputQueued()
        }
        do {
            try terminal.start(commandLine: commandLine, directory: directory,
                               columns: screen.columns, rows: screen.rows)
            self.terminal = terminal
            hasExited = false
        } catch {
            screen.feed(L("\u{1B}[31mCould not start: \(error.localizedDescription)\u{1B}[0m\r\n"))
            reload()
            hasExited = true
            onExit(1)
        }
    }

    func stop() {
        let wasRunning = terminal != nil && !hasExited
        if wasRunning { stopRequested = true }
        terminal?.close()
        terminal = nil
        // Closing the console does not always deliver an exit code, so say it here.
        if wasRunning, programCommandLine != nil {
            screen.feed(L("\r\n\u{1B}[90mProcess stopped by user\u{1B}[0m\r\n"))
            stopAnnounced = true
            reload()
            if isFollowingOutput { scrollToBottom() }
        }
    }

    /// Applies output queued by the reader thread; call on the main thread every frame.
    func drain() {
        let current = generation
        let chunks = inbox.chunks.withLock { queue -> [Data] in
            defer { queue.removeAll() }
            return queue.filter { $0.generation == current }.map(\.data)
        }
        let exited = inbox.exitCode.withLock { code -> UInt32? in
            defer { code = nil }
            return code?.generation == current ? code?.code : nil
        }
        guard !chunks.isEmpty || exited != nil else { return }
        let wasAtBottom = isFollowingOutput
        for chunk in chunks { screen.feed(chunk) }
        if let exited {
            hasExited = true
            terminal = nil
            if programCommandLine == nil {
                screen.feed(L("\r\n\u{1B}[90m[Process exited with code \(exited). Press Enter to start a new shell.]\u{1B}[0m\r\n"))
            } else if stopRequested {
                // The hang-up signal ends the program with a nonzero code; that is not a failure.
                if !stopAnnounced { screen.feed(L("\r\n\u{1B}[90mProcess stopped by user\u{1B}[0m\r\n")) }
            } else {
                let color = exited == 0 ? "32" : "31"
                screen.feed(L("\r\n\u{1B}[\(color)mProcess finished with exit code \(exited)\u{1B}[0m\r\n"))
            }
            stopRequested = false
            stopAnnounced = false
            onExit(exited)
        }
        reload()
        if wasAtBottom { scrollToBottom() }
    }

    // MARK: - Rendering

    private var cellWidth: CGFloat {
        CGFloat(renderer.measure("M").width) * CGFloat(fontSize / Float(renderer.pointSize))
    }

    /// False once the user scrolled up from where output last left the view.
    private var isFollowingOutput: Bool {
        list.contentOffset.y >= lastAutoScrollOffset - lineHeight / 2
    }

    private func scrollToBottom() {
        list.layout()
        let total = screen.scrollback.count + screen.rows
        list.scrollToRow(total - 1, margin: 0)
        lastAutoScrollOffset = list.contentOffset.y
    }

    private func reload() {
        let scrollbackCount = screen.scrollback.count
        let total = scrollbackCount + screen.rows
        list.reloadData(itemCount: total) { [weak self] index in
            guard let self else { return Widget() }
            let isScreenRow = index >= scrollbackCount
            let line = isScreenRow ? self.screen.lines[index - scrollbackCount] : self.screen.scrollback[index]
            var caret: Int?
            if isScreenRow, index - scrollbackCount == self.screen.cursorRow, self.screen.cursorVisible, !self.hasExited {
                caret = self.screen.cursorColumn
            }
            return TerminalRowWidget(renderer: self.renderer, cells: line, fontSize: self.fontSize,
                                     cellWidth: self.cellWidth, caretColumn: caret, isFocused: self.isFocused)
        }
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func environmentDidChange() {
        super.environmentDidChange()
        reload()
    }

    override func layoutSubviews() {
        list.frame = bounds.insetBy(dx: 8, dy: 4)
        list.rowHeight = lineHeight
        list.layout()
        // Fit the console to the widget.
        let columns = max(20, Int((list.bounds.width - 4) / max(1, cellWidth)))
        let rows = max(4, Int(list.bounds.height / lineHeight))
        if columns != screen.columns || rows != screen.rows, list.bounds.width > 0 {
            let wasAtBottom = isFollowingOutput
            screen.resize(columns: columns, rows: rows)
            terminal?.resize(columns: columns, rows: rows)
            reload()
            if wasAtBottom { scrollToBottom() }
        }
        if let start = pendingStart, list.bounds.width > 0 {
            pendingStart = nil
            launch(start.commandLine, in: start.directory)
        }
    }

    // MARK: - Input

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        resolvedInputHandler?.becomeFirstResponder(self)
        return true
    }

    var isMultiline: Bool { true }
    var consumesTabKey: Bool { true }
    var consumesEscapeKey: Bool { true }

    func didBecomeFirstResponder() { isFocused = true; reload() }
    func didResignFirstResponder() { isFocused = false; reload() }

    private func send(_ text: String) {
        if hasExited {
            if text == "\r", programCommandLine == nil { startIfNeeded(in: directory) }
            return
        }
        terminal?.write(Data(text.utf8))
        // Typing returns the view to the prompt.
        scrollToBottom()
    }

    func handleKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down else { return false }
        if let sequence = Self.sequence(for: event, clipboard: { [weak self] in
            self?.resolvedInputHandler?.platform.clipboardString
        }) {
            send(sequence)
            return true
        }
        return false
    }

    /// Bytes a key sends to the shell (xterm conventions), or nil when the key is not for the terminal.
    static func sequence(for event: KeyEvent, clipboard: () -> String?) -> String? {
        #if os(macOS)
        if event.modifiers.contains(.command), case .character(let c) = event.key, c.lowercased() == "v",
           let text = clipboard() {
            return text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        }
        #endif
        let ctrl = event.modifiers.contains(.control)
        if ctrl, case .character(let c) = event.key {
            if c == "v", let text = clipboard() {
                return text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
            }
            // Ctrl+A…Ctrl+Z, Ctrl+[ \ ] ^ _ map to 0x01…0x1F.
            if let ascii = c.lowercased().unicodeScalars.first?.value, (0x61...0x7A).contains(ascii) {
                return String(UnicodeScalar(UInt8(ascii - 0x60)))
            }
            return nil
        }
        switch event.key {
        case .return: return "\r"
        case .backspace: return "\u{7F}"
        case .tab: return "\t"
        case .escape: return "\u{1B}"
        case .up: return "\u{1B}[A"
        case .down: return "\u{1B}[B"
        case .right: return "\u{1B}[C"
        case .left: return "\u{1B}[D"
        case .home: return "\u{1B}[H"
        case .end: return "\u{1B}[F"
        case .delete: return "\u{1B}[3~"
        case .pageUp: return "\u{1B}[5~"
        case .pageDown: return "\u{1B}[6~"
        default:
            let text = event.characters.filter { ch in
                ch.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control }
            }
            return text.isEmpty ? nil : text
        }
    }

    // KeyInputReceiver editing entry points (used by native text input paths).
    func insertCharacter(_ char: Character) { send(String(char)) }
    func deleteBackward() { send("\u{7F}") }
    func deleteForward() { send("\u{1B}[3~") }
    func moveCursor(by delta: Int) { send(delta < 0 ? "\u{1B}[D" : "\u{1B}[C") }
    func moveCursorUp() { send("\u{1B}[A") }
    func moveCursorDown() { send("\u{1B}[B") }
    func submit() { send("\r") }
}

/// Colors for terminal cells in the current theme (VS Code-like ANSI palettes).
enum TerminalPalette {
    private static let lightANSI: [UInt32] = [
        0x000000, 0xCD3131, 0x00A63E, 0x949800, 0x0451A5, 0xBC05BC, 0x0598BC, 0x555555,
        0x666666, 0xCD3131, 0x14A60D, 0xB5BA00, 0x0451A5, 0xBC05BC, 0x0598BC, 0xA5A5A5
    ]
    private static let darkANSI: [UInt32] = [
        0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
        0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xE5E5E5
    ]

    static func color(_ color: TerminalColor, isDark: Bool, fallback: SIMD4<Float>) -> SIMD4<Float> {
        switch color {
        case .default:
            return fallback
        case .rgb(let r, let g, let b):
            return SIMD4(Float(r) / 255, Float(g) / 255, Float(b) / 255, 1)
        case .indexed(let index):
            let value: UInt32
            switch index {
            case 0..<16:
                value = (isDark ? darkANSI : lightANSI)[Int(index)]
            case 16..<232:
                let i = Int(index) - 16
                let steps: [UInt32] = [0, 95, 135, 175, 215, 255]
                value = steps[i / 36] << 16 | steps[(i / 6) % 6] << 8 | steps[i % 6]
            default:
                let gray = UInt32(8 + (Int(index) - 232) * 10)
                value = gray << 16 | gray << 8 | gray
            }
            return SIMD4(Float((value >> 16) & 0xFF) / 255, Float((value >> 8) & 0xFF) / 255, Float(value & 0xFF) / 255, 1)
        }
    }
}

/// One terminal line. Every non-blank run is placed at its own column, so text
/// stays on the cell grid regardless of how labels treat spaces.
private final class TerminalRowWidget: Widget {
    private let renderer: TextRenderer
    private let cells: [TerminalCell]
    private let fontSize: Float
    private let cellWidth: CGFloat
    private let caretColumn: Int?
    private let isFocused: Bool
    private let caret = RectangleWidget()

    init(renderer: TextRenderer, cells: [TerminalCell], fontSize: Float, cellWidth: CGFloat,
         caretColumn: Int?, isFocused: Bool) {
        self.renderer = renderer
        self.cells = cells
        self.fontSize = fontSize
        self.cellWidth = cellWidth
        self.caretColumn = caretColumn
        self.isFocused = isFocused
        super.init()
        isHitTestVisible = false
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        removeAllChildren()

        func colors(_ style: TerminalStyle) -> (SIMD4<Float>, SIMD4<Float>?) {
            var fg = TerminalPalette.color(style.foreground, isDark: isDark, fallback: palette.text)
            var bg: SIMD4<Float>? = style.background == .default
                ? nil : TerminalPalette.color(style.background, isDark: isDark, fallback: palette.island)
            if style.inverse {
                let oldForeground = fg
                fg = bg ?? palette.island
                bg = oldForeground
            }
            return (fg, bg)
        }

        // Backgrounds first: one rectangle per run of equal style with a background.
        var i = 0
        while i < cells.count {
            let style = cells[i].style
            let runStart = i
            while i < cells.count, cells[i].style == style { i += 1 }
            if let bg = colors(style).1 {
                let rect = RectangleWidget()
                rect.color = bg
                rect.frame = CGRect(x: CGFloat(runStart) * cellWidth, y: 0,
                                    width: CGFloat(i - runStart) * cellWidth, height: bounds.height)
                addChild(rect)
            }
        }

        // Text: each run of non-blank cells with one style, at its column.
        i = 0
        while i < cells.count {
            guard cells[i].character != " " else { i += 1; continue }
            let style = cells[i].style
            let runStart = i
            var text = ""
            while i < cells.count, cells[i].character != " ", cells[i].style == style {
                text.append(cells[i].character)
                i += 1
            }
            let label = TextWidget(textRenderer: renderer)
            label.fontSize = fontSize
            label.string = text
            label.color = colors(style).0
            let size = label.layoutSize(CGSize(width: CGFloat.greatestFiniteMagnitude, height: bounds.height))
            label.frame = CGRect(x: CGFloat(runStart) * cellWidth, y: ((bounds.height - size.height) / 2).rounded(),
                                 width: size.width + 1, height: size.height)
            addChild(label)
            label.layout()
        }

        if let caretColumn {
            var color = palette.accent
            color.w = isFocused ? 0.45 : 0.6
            caret.color = color
            caret.frame = CGRect(x: CGFloat(caretColumn) * cellWidth, y: 2,
                                 width: isFocused ? cellWidth : 2, height: bounds.height - 4)
            addChild(caret)
        }
    }
}

/// Terminal tool window chrome: a header with restart and hide, above the terminal.
final class TerminalPane: Widget {
    /// The shown terminal; each project has its own (see `show(_:project:)`).
    private(set) var terminal: TerminalView
    var onCollapse: () -> Void = {}
    var onRestart: () -> Void = {}
    private let title: Label
    private let restart: IconButton
    private let collapse: IconButton

    init(renderer: TextRenderer) {
        terminal = TerminalView(renderer: renderer)
        title = Label(renderer, L("Terminal"), size: 13, role: .primary)
        restart = IconButton(.refresh, side: 24, iconSize: 14, accessibility: L("Restart shell")) {}
        collapse = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide terminal")) {}
        super.init()
        clipsToBounds = true
        title.isHitTestVisible = false
        for w in [title, restart, collapse, terminal] as [Widget] { addChild(w) }
        restart.onPress = { [weak self] in self?.onRestart() }
        collapse.onPress = { [weak self] in self?.onCollapse() }
    }

    /// Swaps in another project's terminal; the one taken out keeps its shell and history.
    func show(_ next: TerminalView, project: String?) {
        title.string = project.map { L("Terminal: \($0)") } ?? L("Terminal")
        guard next !== terminal else {
            setNeedsLayout()
            return
        }
        terminal.removeFromParent()
        terminal = next
        addChild(next)
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let header: CGFloat = 36
        let size = title.layoutSize(CGSize(width: 400, height: header))
        title.frame = CGRect(x: 12, y: 0, width: size.width, height: header)
        title.layout()
        collapse.frame = CGRect(x: bounds.width - 32, y: 6, width: 24, height: 24)
        collapse.layout()
        restart.frame = CGRect(x: bounds.width - 60, y: 6, width: 24, height: 24)
        restart.layout()
        terminal.frame = CGRect(x: 0, y: header, width: bounds.width, height: max(0, bounds.height - header - 4))
        terminal.layout()
    }
}

/// The bottom island: switches between Problems, Terminal, Build/Run, Debug, and Git Log.
final class BottomHost: Widget {
    enum Tool: Hashable { case problems, terminal, run, debug, git, tests, packages, logcat }

    var tool: Tool = .problems { didSet { if tool != oldValue { setNeedsLayout() } } }
    private let panes: [Tool: Widget]

    init(panes: [Tool: Widget]) {
        self.panes = panes
        super.init()
        clipsToBounds = true
        for pane in panes.values { addChild(pane) }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        for (kind, pane) in panes {
            if kind == tool {
                pane.isHitTestVisible = true
                pane.frame = bounds
                pane.layout()
            } else {
                pane.frame = .zero
                pane.isHitTestVisible = false
            }
        }
    }
}

/// Output and exit status handed from the reader thread to the main thread.
private final class TerminalInbox: Sendable {
    let chunks = Mutex<[(generation: Int, data: Data)]>([])
    let exitCode = Mutex<(generation: Int, code: UInt32)?>(nil)
}

/// The Run tool window: the running program's console with rerun and stop.
final class RunPane: Widget {
    let terminal: TerminalView
    var onCollapse: () -> Void = {}
    var onRerun: () -> Void = {}
    var onStop: () -> Void = {}
    var title: String = L("Run") { didSet { titleLabel.string = title; setNeedsLayout() } }
    var isRunning = false { didSet { stopButton.isEnabled = isRunning } }
    private let titleLabel: Label
    private let rerunButton: IconButton
    private let stopButton: IconButton
    private let collapseButton: IconButton

    init(renderer: TextRenderer) {
        terminal = TerminalView(renderer: renderer)
        titleLabel = Label(renderer, L("Run"), size: 13, role: .primary)
        rerunButton = IconButton(.refresh, side: 24, iconSize: 14, accessibility: L("Rerun")) {}
        stopButton = IconButton(.stop, side: 24, iconSize: 14, accessibility: L("Stop")) {}
        collapseButton = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide Run")) {}
        super.init()
        clipsToBounds = true
        titleLabel.isHitTestVisible = false
        stopButton.isEnabled = false
        for w in [titleLabel, rerunButton, stopButton, collapseButton, terminal] as [Widget] { addChild(w) }
        rerunButton.onPress = { [weak self] in self?.onRerun() }
        stopButton.onPress = { [weak self] in self?.onStop() }
        collapseButton.onPress = { [weak self] in self?.onCollapse() }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func layoutSubviews() {
        let header: CGFloat = 36
        let size = titleLabel.layoutSize(CGSize(width: bounds.width - 120, height: header))
        titleLabel.frame = CGRect(x: 12, y: 0, width: min(size.width, bounds.width - 120), height: header)
        titleLabel.layout()
        collapseButton.frame = CGRect(x: bounds.width - 32, y: 6, width: 24, height: 24)
        collapseButton.layout()
        stopButton.frame = CGRect(x: bounds.width - 60, y: 6, width: 24, height: 24)
        stopButton.layout()
        rerunButton.frame = CGRect(x: bounds.width - 88, y: 6, width: 24, height: 24)
        rerunButton.layout()
        terminal.frame = CGRect(x: 0, y: header, width: bounds.width, height: max(0, bounds.height - header - 4))
        terminal.layout()
    }
}

extension TerminalView {
    /// Shows text that does not come from a process (debug console output).
    func appendOutput(_ text: String) {
        screenForOutput.feed(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n"))
        refreshAfterOutput()
    }
}
