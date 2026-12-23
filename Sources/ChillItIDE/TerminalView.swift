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
    private let list: TerminalListWidget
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

    /// A plain click opens links (Run, Debug); otherwise Ctrl/Cmd+click does, so a click in a shell stays a click.
    var opensLinksOnPlainClick = false
    var onOpenURL: (URL) -> Void = { _ in }
    /// A file from the output, with a 0-based line and column when the output named one.
    var onOpenFile: (URL, Int?, Int?) -> Void = { _, _, _ in }
    /// Shows a context menu at a point in window coordinates.
    var onShowMenu: (CGPoint, [DropdownMenuOverlay.Item]) -> Void = { _, _ in }

    /// Selection ends in absolute line numbers (see `TerminalScreen.absoluteLine`), so they stay on
    /// their text while old lines are trimmed. `anchor` is where the selection began, `head` where it ends.
    private var anchor: (start: TerminalPosition, end: TerminalPosition)?
    private var head: (start: TerminalPosition, end: TerminalPosition)?
    private enum Granularity { case character, word, line }
    private var granularity = Granularity.character
    private var isSelecting = false
    /// Where the pointer is while selecting, in list coordinates; past an edge it scrolls the output.
    private var dragPoint: CGPoint = .zero
    /// A link pressed with the click that opens it; it opens on release unless the press became a selection.
    private var pressedLink: TerminalLink?
    /// The link under the pointer, in absolute lines; it is underlined.
    private var hoveredLink: TerminalLink?
    private var resolvedFiles: [String: URL?] = [:]
    /// The search field over the output (Ctrl+F), its match count, and where the text was found.
    private var findField: TerminalFindField?
    private var findCount: Label?
    private var findMatches: [TerminalMatch] = []
    private var findIndex = 0
    /// The caret blinks while the terminal has focus, like the editor's.
    private var caretBlink = CaretBlink()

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
        list = TerminalListWidget(itemCount: 0, rowHeight: 20, rowSpacing: 0) { _ in Widget() }
        super.init()
        cursor = .iBeam
        clipsToBounds = true
        accessibilityLabel = L("Terminal")
        list.owner = self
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
        resetBlink()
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
        let selection = selectionRange
        let link = hoveredLink
        list.reloadData(itemCount: total) { [weak self] index in
            guard let self else { return Widget() }
            let isScreenRow = index >= scrollbackCount
            let line = isScreenRow ? self.screen.lines[index - scrollbackCount] : self.screen.scrollback[index]
            var caret: Int?
            if isScreenRow, index - scrollbackCount == self.screen.cursorRow, self.screen.cursorVisible, !self.hasExited,
               !self.isFocused || self.caretBlink.isVisible {
                caret = self.screen.cursorColumn
            }
            let absolute = self.screen.absoluteLine(index)
            return TerminalRowWidget(renderer: self.renderer, cells: line, fontSize: self.fontSize,
                                     cellWidth: self.cellWidth, caretColumn: caret, isFocused: self.isFocused,
                                     selection: selection.flatMap { Self.columns(of: $0, onLine: absolute) }
                                         .map { TerminalScreen.wholeCharacters($0, in: line) },
                                     link: link.flatMap { Self.columns(of: ($0.start, $0.end), onLine: absolute) })
        }
        setNeedsLayout()
    }

    /// The columns of `range` on one line; `Int.max` as the end runs to the end of the line.
    private static func columns(of range: (start: TerminalPosition, end: TerminalPosition), onLine line: Int) -> Range<Int>? {
        guard line >= range.start.line, line <= range.end.line else { return nil }
        let from = line == range.start.line ? range.start.column : 0
        let to = line == range.end.line ? range.end.column : Int.max
        return from < to ? from..<to : nil
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        autoscrollSelection(dt: dt)
        if isFocused, !hasExited, terminal != nil, caretBlink.tick() { reload() }
    }

    /// Shows the caret again and restarts its blink: after typing and new output.
    private func resetBlink() { caretBlink.restart() }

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
        if let field = findField, let count = findCount {
            let width = min(260, max(120, bounds.width - 120))
            field.frame = CGRect(x: bounds.width - width - 78, y: 4, width: width, height: 26)
            field.layout()
            count.frame = CGRect(x: field.frame.maxX + 8, y: 4, width: 64, height: 26)
            count.layout()
        }
    }

    // MARK: - Find

    /// Ctrl+F: a search field over the output; the newest match is shown first.
    func showFind() {
        if findField == nil {
            let field = TerminalFindField(textRenderer: renderer, placeholder: L("Find in output"))
            field.fontSize = 12
            field.onChange = { [weak self] _ in self?.updateFind() }
            field.onStep = { [weak self] forward in self?.stepFind(forward: forward) }
            field.onClose = { [weak self] in self?.closeFind() }
            let count = Label(FontRegistry.shared.renderer(for: .body) ?? renderer, "", size: 11, role: .muted)
            count.isHitTestVisible = false
            let selected = selectedText
            if !selected.isEmpty, !selected.contains("\n") { field.text = selected }
            addChild(field)
            addChild(count)
            findField = field
            findCount = count
        }
        setNeedsLayout()
        layout()
        guard let field = findField else { return }
        resolvedInputHandler?.becomeFirstResponder(field)
        field.selectAll()
        updateFind()
    }

    func closeFind() {
        findField?.removeFromParent()
        findCount?.removeFromParent()
        findField = nil
        findCount = nil
        findMatches = []
        resolvedInputHandler?.becomeFirstResponder(self)
        setNeedsLayout()
    }

    private func updateFind() {
        findMatches = screen.matches(of: findField?.text ?? "")
        findIndex = max(0, findMatches.count - 1)
        showMatch()
    }

    private func stepFind(forward: Bool) {
        guard !findMatches.isEmpty else { return }
        findIndex = (findIndex + (forward ? 1 : findMatches.count - 1)) % findMatches.count
        showMatch()
    }

    /// Selects the current match, scrolls to it and shows "3/12".
    private func showMatch() {
        let query = findField?.text ?? ""
        findCount?.string = findMatches.isEmpty ? (query.isEmpty ? "" : L("No matches")) : "\(findIndex + 1)/\(findMatches.count)"
        if findMatches.indices.contains(findIndex) {
            let match = findMatches[findIndex]
            anchor = (match.start, match.start)
            head = (match.end, match.end)
            granularity = .character
            list.layout()
            list.scrollToRow(max(0, screen.lineIndex(match.start.line)), margin: lineHeight * 2)
        } else {
            anchor = nil
            head = nil
        }
        reload()
        setNeedsLayout()
    }

    // MARK: - Input

    override func touchBegan(at localPoint: CGPoint) -> Bool {
        resolvedInputHandler?.becomeFirstResponder(self)
        return true
    }

    var isMultiline: Bool { true }
    var consumesTabKey: Bool { true }
    var consumesEscapeKey: Bool { true }

    func didBecomeFirstResponder() { isFocused = true; resetBlink(); reload() }
    func didResignFirstResponder() { isFocused = false; reload() }

    private func send(_ text: String) {
        // Typing replaces the selection, as in other terminals.
        if selectionRange != nil { clearSelection() }
        resetBlink()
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
        if handleClipboardKey(event) { return true }
        if handleScrollKey(event) { return true }
        if handleSelectionKey(event) { return true }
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
        if event.modifiers.contains(.command), case .character(let c) = event.physicalKey, c.lowercased() == "v",
           let text = clipboard() {
            return text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        }
        #endif
        let ctrl = event.modifiers.contains(.control)
        // The physical key, so Ctrl+C still interrupts on a Russian layout.
        if ctrl, case .character(let c) = event.physicalKey {
            if c == "v", let text = clipboard() {
                return text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
            }
            // Ctrl+A…Ctrl+Z, Ctrl+[ \ ] ^ _ map to 0x01…0x1F.
            if let ascii = c.lowercased().unicodeScalars.first?.value, (0x61...0x7A).contains(ascii) {
                return String(UnicodeScalar(UInt8(ascii - 0x60)))
            }
            return nil
        }
        let shift = event.modifiers.contains(.shift), alt = event.modifiers.contains(.option)
        #if os(macOS)
        // As in Terminal.app and iTerm: Option+arrows jump words, Cmd+arrows go to the line's edges.
        if event.modifiers.contains(.command) {
            switch event.key {
            case .left: return "\u{01}"
            case .right: return "\u{05}"
            case .backspace: return "\u{15}"
            default: return nil
            }
        }
        if alt, !ctrl {
            switch event.key {
            case .left: return "\u{1B}b"
            case .right: return "\u{1B}f"
            case .backspace: return "\u{1B}\u{7F}"
            default: break
            }
        }
        #endif
        // xterm encodes Shift, Alt and Ctrl on cursor and editing keys: ESC [1;5D is Ctrl+Left.
        let modifierCode = 1 + (shift ? 1 : 0) + (alt ? 2 : 0) + (ctrl ? 4 : 0)
        func cursorKey(_ final: String) -> String {
            modifierCode == 1 ? "\u{1B}[\(final)" : "\u{1B}[1;\(modifierCode)\(final)"
        }
        func tildeKey(_ number: Int) -> String {
            modifierCode == 1 ? "\u{1B}[\(number)~" : "\u{1B}[\(number);\(modifierCode)~"
        }
        switch event.key {
        case .return: return "\r"
        case .backspace:
            // Ctrl+Backspace deletes a word: ConPTY reads 0x08 as Ctrl+Backspace, Unix shells use ^W.
            #if os(Windows)
            if ctrl { return "\u{08}" }
            #else
            if ctrl { return "\u{17}" }
            #endif
            return alt ? "\u{1B}\u{7F}" : "\u{7F}"
        case .tab: return shift ? "\u{1B}[Z" : "\t"
        case .escape: return "\u{1B}"
        case .up: return cursorKey("A")
        case .down: return cursorKey("B")
        case .right: return cursorKey("C")
        case .left: return cursorKey("D")
        case .home: return cursorKey("H")
        case .end: return cursorKey("F")
        case .insert: return tildeKey(2)
        case .delete: return tildeKey(3)
        case .pageUp: return tildeKey(5)
        case .pageDown: return tildeKey(6)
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
    private let selection: Range<Int>?
    private let link: Range<Int>?
    private let caret = RectangleWidget()

    init(renderer: TextRenderer, cells: [TerminalCell], fontSize: Float, cellWidth: CGFloat,
         caretColumn: Int?, isFocused: Bool, selection: Range<Int>? = nil, link: Range<Int>? = nil) {
        self.renderer = renderer
        self.cells = cells
        self.fontSize = fontSize
        self.cellWidth = cellWidth
        self.caretColumn = caretColumn
        self.isFocused = isFocused
        self.selection = selection
        self.link = link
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

        // The selection, over the backgrounds and under the text; to the end of the line it reaches the edge.
        if let selection {
            let rect = RectangleWidget()
            rect.color = isFocused ? palette.textSelection : palette.selectionInactive
            let x = CGFloat(selection.lowerBound) * cellWidth
            let maxX = selection.upperBound >= max(cells.count, 1) ? bounds.width : CGFloat(selection.upperBound) * cellWidth
            rect.frame = CGRect(x: x, y: 0, width: max(0, maxX - x), height: bounds.height)
            addChild(rect)
        }

        // Underlines: styled text, and the link under the pointer in the link color.
        let underlineY = (bounds.height * 0.5 + CGFloat(fontSize) * 0.62).rounded()
        i = 0
        while i < cells.count {
            guard cells[i].style.underline else { i += 1; continue }
            let style = cells[i].style, runStart = i
            while i < cells.count, cells[i].style.underline, cells[i].style == style { i += 1 }
            let rect = RectangleWidget()
            rect.color = colors(style).0
            rect.frame = CGRect(x: CGFloat(runStart) * cellWidth, y: underlineY,
                                width: CGFloat(i - runStart) * cellWidth, height: 1)
            addChild(rect)
        }
        if let link {
            let end = min(link.upperBound, cells.count)
            if link.lowerBound < end {
                let rect = RectangleWidget()
                rect.color = palette.link
                rect.frame = CGRect(x: CGFloat(link.lowerBound) * cellWidth, y: underlineY,
                                    width: CGFloat(end - link.lowerBound) * cellWidth, height: 1)
                addChild(rect)
            }
        }

        // Text: each run of non-blank cells with one style, at its column.
        i = 0
        while i < cells.count {
            guard cells[i].character != " " else { i += 1; continue }
            let style = cells[i].style
            let runStart = i
            let inLink = link.map { $0.contains(runStart) } ?? false
            var text = ""
            // A wide character is placed alone: its font may advance by something else than two cells.
            let isWide = cells[i].width == .wide
            repeat {
                text.append(cells[i].character)
                i += 1
            } while !isWide && i < cells.count && cells[i].character != " " && cells[i].width != .wide
                && cells[i].style == style && (link.map { $0.contains(i) } ?? false) == inLink
            let label = TextWidget(textRenderer: renderer)
            label.fontSize = fontSize
            label.string = text
            label.color = inLink ? palette.link : colors(style).0
            let size = label.layoutSize(CGSize(width: CGFloat.greatestFiniteMagnitude, height: bounds.height))
            let inset = isWide ? max(0, (2 * cellWidth - size.width) / 2) : 0
            label.frame = CGRect(x: CGFloat(runStart) * cellWidth + inset, y: ((bounds.height - size.height) / 2).rounded(),
                                 width: size.width + 1, height: size.height)
            addChild(label)
            label.layout()
        }

        // The caret: a bar like the editor's, so it does not look like selected text; dim without focus.
        if let caretColumn {
            var color = palette.text
            color.w = isFocused ? 1 : 0.35
            caret.color = color
            caret.frame = CGRect(x: CGFloat(caretColumn) * cellWidth, y: 2, width: 2, height: bounds.height - 4)
            addChild(caret)
        }
    }
}

/// The terminals of one project, each in a tab with a shell of its own.
final class TerminalGroup {
    private(set) var terminals: [TerminalView]
    private(set) var titles: [String]
    var selected = 0 { didSet { selected = min(max(0, selected), terminals.count - 1) } }
    private var created = 1

    init(_ first: TerminalView) {
        terminals = [first]
        titles = [L("Local")]
    }

    var current: TerminalView { terminals[selected] }

    func add(_ terminal: TerminalView) {
        created += 1
        terminals.append(terminal)
        titles.append(L("Local (\(created))"))
        selected = terminals.count - 1
    }

    /// Takes a tab away; the one to its left (or the first) is shown next.
    func remove(at index: Int) {
        guard terminals.indices.contains(index), terminals.count > 1 else { return }
        terminals.remove(at: index)
        titles.remove(at: index)
        if selected >= index { selected = max(0, selected - 1) }
    }
}

/// Terminal tool window chrome: a header with the terminal tabs, a new-terminal button, restart and
/// hide, above the shown terminal.
final class TerminalPane: Widget {
    /// The shown terminal; each project has its own group of them (see `show(_:project:)`).
    private(set) var terminal: TerminalView
    private(set) var group: TerminalGroup
    var onCollapse: () -> Void = {}
    var onRestart: () -> Void = {}
    var onNewTerminal: () -> Void = {}
    var onSelectTerminal: (Int) -> Void = { _ in }
    var onCloseTerminal: (Int) -> Void = { _ in }
    private let renderer: TextRenderer
    private var project: String?
    private let title: Label
    private var chips: [TerminalTabChip] = []
    private let newTerminal: IconButton
    private let restart: IconButton
    private let collapse: IconButton

    init(renderer: TextRenderer) {
        self.renderer = renderer
        terminal = TerminalView(renderer: renderer)
        group = TerminalGroup(terminal)
        title = Label(renderer, L("Terminal"), size: 13, role: .primary)
        newTerminal = IconButton(.plus, side: 24, iconSize: 14, accessibility: L("New Terminal")) {}
        restart = IconButton(.refresh, side: 24, iconSize: 14, accessibility: L("Restart shell")) {}
        collapse = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide terminal")) {}
        super.init()
        clipsToBounds = true
        title.isHitTestVisible = false
        for w in [title, newTerminal, restart, collapse, terminal] as [Widget] { addChild(w) }
        newTerminal.onPress = { [weak self] in self?.onNewTerminal() }
        restart.onPress = { [weak self] in self?.onRestart() }
        collapse.onPress = { [weak self] in self?.onCollapse() }
        rebuildChips()
    }

    /// Shows another project's terminals; the ones taken out keep their shells and history.
    func show(_ next: TerminalGroup, project: String?) {
        self.project = project
        group = next
        refresh()
    }

    /// Shows the group's selected terminal and its tabs again, after one was added, chosen or closed.
    func refresh() {
        title.string = project.map { L("Terminal: \($0)") } ?? L("Terminal")
        let next = group.current
        if next !== terminal {
            terminal.removeFromParent()
            terminal = next
            addChild(next)
        }
        rebuildChips()
        setNeedsLayout()
    }

    private func rebuildChips() {
        for chip in chips { chip.removeFromParent() }
        chips = group.titles.enumerated().map { index, name in
            let chip = TerminalTabChip(renderer: renderer, title: name, isSelected: index == group.selected,
                                       closable: group.terminals.count > 1)
            chip.onPress = { [weak self] in self?.onSelectTerminal(index) }
            chip.onClose = { [weak self] in self?.onCloseTerminal(index) }
            addChild(chip)
            return chip
        }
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
        // Tabs after the title, then the new-terminal button; past the space they are left out.
        var x = title.frame.maxX + 12
        let limit = bounds.width - 96
        for chip in chips {
            let width = chip.sizeThatFits(CGSize(width: 200, height: 24)).width
            if x + width > limit - 28 {
                chip.frame = .zero
                continue
            }
            chip.frame = CGRect(x: x, y: 6, width: width, height: 24)
            chip.layout()
            x += width + 4
        }
        newTerminal.frame = CGRect(x: min(x, limit - 24), y: 6, width: 24, height: 24)
        newTerminal.layout()
        terminal.frame = CGRect(x: 0, y: header, width: bounds.width, height: max(0, bounds.height - header - 4))
        terminal.layout()
    }
}

/// One terminal tab: its name, highlighted when shown, with a close button when there are several.
private final class TerminalTabChip: Widget {
    var onPress: () -> Void = {}
    var onClose: () -> Void = {}
    private let background = RectangleWidget()
    private let label: Label
    private let close: IconButton?
    private let isSelected: Bool
    private var isHovered = false

    init(renderer: TextRenderer, title: String, isSelected: Bool, closable: Bool) {
        self.isSelected = isSelected
        label = Label(renderer, title, size: 12, role: isSelected ? .primary : .secondary)
        close = closable ? IconButton(.close, side: 16, iconSize: 9, accessibility: L("Close Terminal")) {} : nil
        super.init()
        background.cornerRadius = 6
        background.isHitTestVisible = false
        label.isHitTestVisible = false
        addChild(background)
        addChild(label)
        if let close {
            close.onPress = { [weak self] in self?.onClose() }
            addChild(close)
        }
        accessibilityLabel = title
    }

    override var wantsHover: Bool { true }
    override func hoverBegan() { isHovered = true; setNeedsLayout() }
    override func hoverEnded() { isHovered = false; setNeedsLayout() }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let text = label.layoutSize(CGSize(width: 200, height: 24))
        return CGSize(width: ceil(text.width) + 20 + (close == nil ? 0 : 16), height: 24)
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        if bounds.contains(localPoint) { onPress() }
        return true
    }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.color = isSelected ? palette.selectionInactive : isHovered ? palette.hover : .zero
        let text = label.layoutSize(CGSize(width: 200, height: bounds.height))
        label.frame = CGRect(x: 10, y: ((bounds.height - text.height) / 2).rounded(), width: ceil(text.width) + 1, height: text.height)
        label.layout()
        if let close {
            close.frame = CGRect(x: bounds.width - 22, y: (bounds.height - 16) / 2, width: 16, height: 16)
            close.layout()
        }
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

// MARK: - Selection and links

extension TerminalView {
    /// The selected text's ends, in order, in absolute lines; nil when nothing is selected.
    fileprivate var selectionRange: (start: TerminalPosition, end: TerminalPosition)? {
        guard let anchor, let head else { return nil }
        let start = min(anchor.start, head.start), end = max(anchor.end, head.end)
        return start < end ? (start, end) : nil
    }

    var selectedText: String {
        guard let range = selectionRange else { return "" }
        let start = TerminalPosition(line: max(0, screen.lineIndex(range.start.line)),
                                     column: screen.lineIndex(range.start.line) < 0 ? 0 : range.start.column)
        let end = TerminalPosition(line: screen.lineIndex(range.end.line), column: range.end.column)
        guard end.line >= 0 else { return "" }
        return screen.text(from: start, to: end)
    }

    /// The middle of a cell in window coordinates (line index as in `TerminalScreen.line(at:)`); for tests.
    func windowPoint(line index: Int, column: Int) -> CGPoint {
        let origin = list.absoluteFrame.origin
        return CGPoint(x: origin.x + (CGFloat(column) + 0.5) * cellWidth,
                       y: origin.y + (CGFloat(index) + 0.5) * lineHeight - list.contentOffset.y)
    }

    var hoveredLinkTarget: TerminalLinkTarget? { hoveredLink?.target }

    func selectAll() {
        let last = screen.absoluteLine(screen.lineCount - 1)
        anchor = (TerminalPosition(line: screen.absoluteLine(0), column: 0), TerminalPosition(line: screen.absoluteLine(0), column: 0))
        head = (TerminalPosition(line: last, column: Int.max), TerminalPosition(line: last, column: Int.max))
        reload()
    }

    func clearSelection() {
        guard anchor != nil || head != nil else { return }
        anchor = nil
        head = nil
        reload()
    }

    /// Copies the selection and clears it, as Windows Terminal does.
    func copySelection() {
        let text = selectedText
        guard !text.isEmpty else { return }
        resolvedInputHandler?.platform.clipboardString = text
        clearSelection()
    }

    private func paste() {
        guard let text = resolvedInputHandler?.platform.clipboardString, !text.isEmpty else { return }
        send(text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r"))
    }

    /// Selects with the keyboard, as in an editor, starting at the caret: Shift+arrows by a
    /// character or line, Ctrl+Shift+Left/Right by a word, Shift+Home/End to the line's edges
    /// (Option+Shift for words and Cmd+Shift+Left/Right for edges on macOS). Shells such as
    /// cmd.exe cannot select, so the terminal does it; typing then replaces the selection.
    fileprivate func handleSelectionKey(_ event: KeyEvent) -> Bool {
        let mods = event.modifiers
        guard mods.contains(.shift) else { return false }
        #if os(macOS)
        let wordModifiers: KeyModifiers = [.shift, .option]
        let edgeModifiers: KeyModifiers = [.shift, .command]
        #else
        let wordModifiers: KeyModifiers = [.shift, .control]
        let edgeModifiers: KeyModifiers = .shift
        #endif
        enum Step { case character(Int), word(Bool), line(Int), edge(Bool) }
        let step: Step
        switch event.key {
        case .left, .right:
            let forward = event.key == .right
            if mods == .shift { step = .character(forward ? 1 : -1) }
            else if mods == wordModifiers { step = .word(forward) }
            else if mods == edgeModifiers { step = .edge(forward) }
            else { return false }
        case .up where mods == .shift: step = .line(-1)
        case .down where mods == .shift: step = .line(1)
        case .home where mods == .shift: step = .edge(false)
        case .end where mods == .shift: step = .edge(true)
        default: return false
        }

        // Where the selection's moving end is now: its head, else the caret.
        let caret = TerminalPosition(line: screen.absoluteLine(screen.scrollback.count + screen.cursorRow),
                                     column: screen.cursorColumn)
        var current = caret
        if let head, let anchor {
            current = head.end > anchor.start ? head.end : head.start
        }
        var index = min(max(0, screen.lineIndex(current.line)), screen.lineCount - 1)
        func columns(_ index: Int) -> [Int] { TerminalScreen.characters(of: screen.line(at: index)).columns }
        func length(_ index: Int) -> Int { columns(index).last ?? 0 }
        var column = min(current.column, length(index))
        switch step {
        case .character(let delta):
            let stops = columns(index)
            if let next = delta > 0 ? stops.first(where: { $0 > column }) : stops.last(where: { $0 < column }) {
                column = next
            } else if delta < 0, index > 0 {
                index -= 1
                column = length(index)
            } else if delta > 0, index < screen.lineCount - 1 {
                index += 1
                column = 0
            }
        case .word(let forward):
            let (text, stops) = TerminalScreen.characters(of: screen.line(at: index))
            if forward, column >= length(index), index < screen.lineCount - 1 {
                index += 1
                column = 0
            } else if !forward, column == 0, index > 0 {
                index -= 1
                column = length(index)
            } else {
                let from = stops.firstIndex { $0 >= column } ?? text.count
                column = stops[min(CodeEditorWidget.wordBoundary(in: String(text), from: from, forward: forward), text.count)]
            }
        case .line(let delta):
            index = min(max(0, index + delta), screen.lineCount - 1)
            column = min(column, length(index))
        case .edge(let end):
            column = end ? length(index) : 0
        }
        let next = TerminalPosition(line: screen.absoluteLine(index), column: column)
        if anchor == nil || head == nil { anchor = (caret, caret) }
        head = (next, next)
        granularity = .character
        reload()
        list.layout()
        list.scrollToRow(index, margin: lineHeight)
        return true
    }

    /// Scrolls the output without sending anything: Shift+PgUp/PgDn by a page, Ctrl+Shift+Up/Down
    /// by a line, Ctrl+Shift+Home/End to the top or bottom (Cmd+Shift on macOS).
    fileprivate func handleScrollKey(_ event: KeyEvent) -> Bool {
        #if os(macOS)
        let lineScroll: KeyModifiers = [.command, .shift]
        #else
        let lineScroll: KeyModifiers = [.control, .shift]
        #endif
        let mods = event.modifiers
        let page = max(lineHeight, list.bounds.height - lineHeight)
        var delta: CGFloat?
        switch event.key {
        case .pageUp where mods == .shift: delta = -page
        case .pageDown where mods == .shift: delta = page
        case .up where mods == lineScroll: delta = -lineHeight
        case .down where mods == lineScroll: delta = lineHeight
        case .home where mods == lineScroll: delta = -list.contentOffset.y
        case .end where mods == lineScroll:
            scrollToBottom()
            return true
        default: break
        }
        guard let delta else { return false }
        _ = list.scroll(by: CGPoint(x: 0, y: delta))
        return true
    }

    /// Clears the output without stopping what runs.
    func clearOutput() {
        clearSelection()
        hoveredLink = nil
        screen.feed("\u{1B}[2J\u{1B}[3J\u{1B}[H")
        reload()
    }

    /// Copy: Ctrl+Shift+C always, Ctrl+C when text is selected (otherwise it interrupts the program),
    /// Cmd+C on macOS. Paste: Ctrl+Shift+V. Shift+Insert / Ctrl+Insert as in Windows consoles.
    fileprivate func handleClipboardKey(_ event: KeyEvent) -> Bool {
        let mods = event.modifiers
        #if os(macOS)
        if mods.contains(.command), case .character(let c) = event.physicalKey {
            switch c.lowercased() {
            case "c": copySelection(); return true
            case "a": selectAll(); return true
            default: break
            }
        }
        #endif
        if mods.contains(.control), case .character(let c) = event.physicalKey {
            switch c.lowercased() {
            case "c" where mods.contains(.shift):
                copySelection()
                return true
            case "c" where selectionRange != nil:
                copySelection()
                return true
            case "v" where mods.contains(.shift):
                paste()
                return true
            case "a" where mods.contains(.shift):
                selectAll()
                return true
            default: break
            }
        }
        if event.key == .insert {
            if mods == .control { copySelection(); return true }
            if mods == .shift { paste(); return true }
        }
        return false
    }

    // MARK: Pointer (list coordinates)

    /// The cell boundary nearest a point (for selecting) or the cell under it (for links).
    private func position(at point: CGPoint, nearestBoundary: Bool) -> TerminalPosition {
        let index = Int(((point.y + list.contentOffset.y) / max(1, lineHeight)).rounded(.down))
        let clampedIndex = min(max(0, index), max(0, screen.lineCount - 1))
        let x = max(0, point.x) / max(1, cellWidth)
        var column = nearestBoundary ? Int(x.rounded()) : Int(x)
        // Above all lines is the start; below them the end.
        if index < 0 { column = 0 }
        if index >= screen.lineCount { column = Int.max }
        return TerminalPosition(line: screen.absoluteLine(clampedIndex), column: column)
    }

    /// The unit around a position that a click of the current kind selects.
    private func unit(at position: TerminalPosition) -> (start: TerminalPosition, end: TerminalPosition) {
        let index = screen.lineIndex(position.line)
        switch granularity {
        case .character:
            return (position, position)
        case .word:
            let cells = screen.line(at: index)
            let column = min(position.column, max(0, cells.count - 1))
            let range = screen.wordRange(at: TerminalPosition(line: index, column: column))
            return (TerminalPosition(line: position.line, column: range.lowerBound),
                    TerminalPosition(line: position.line, column: range.upperBound))
        case .line:
            let lines = screen.logicalLine(containing: index)
            return (TerminalPosition(line: screen.absoluteLine(lines.lowerBound), column: 0),
                    TerminalPosition(line: screen.absoluteLine(lines.upperBound), column: Int.max))
        }
    }

    /// The link at a point, in absolute lines, if it can be opened.
    private func link(at point: CGPoint) -> TerminalLink? {
        let index = Int(((point.y + list.contentOffset.y) / max(1, lineHeight)).rounded(.down))
        guard index >= 0, index < screen.lineCount, point.x >= 0 else { return nil }
        let column = Int(point.x / max(1, cellWidth))
        guard var found = screen.link(at: TerminalPosition(line: index, column: column)),
              resolve(found.target) != nil else { return nil }
        found.start.line = screen.absoluteLine(found.start.line)
        found.end.line = screen.absoluteLine(found.end.line)
        return found
    }

    private enum Destination { case web(URL), file(URL, Int?, Int?) }

    private func resolve(_ target: TerminalLinkTarget) -> Destination? {
        switch target {
        case .url(let text):
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
                  ["http", "https", "ftp", "file"].contains(scheme) else { return nil }
            return .web(url)
        case .file(let path, let line, let column):
            if let cached = resolvedFiles[path] { return cached.map { .file($0, line, column) } }
            let isAbsolute = path.hasPrefix("/") || path.hasPrefix("\\") || path.hasPrefix("~")
                || (path.count > 2 && path.dropFirst().first == ":")
            var url: URL?
            if isAbsolute {
                url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            } else if let directory {
                url = directory.appending(path: path.replacingOccurrences(of: "\\", with: "/"))
            }
            var isFolder: ObjCBool = false
            if let candidate = url, !(FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false), isDirectory: &isFolder) && !isFolder.boolValue) {
                url = nil
            }
            if resolvedFiles.count > 500 { resolvedFiles.removeAll() }
            resolvedFiles[path] = url
            return url.map { .file($0, line, column) }
        }
    }

    private func open(_ link: TerminalLink) {
        switch resolve(link.target) {
        case .web(let url): onOpenURL(url)
        case .file(let url, let line, let column): onOpenFile(url, line, column)
        case nil: break
        }
    }

    fileprivate func listPointerDown(_ event: PointerEvent) -> Bool {
        resolvedInputHandler?.becomeFirstResponder(self)
        if event.button == .secondary {
            showMenu(at: event.position)
            return true
        }
        guard event.button == .primary else { return false }
        let wantsLink = opensLinksOnPlainClick || event.modifiers.contains(.primary)
        pressedLink = event.clickCount == 1 && !event.modifiers.contains(.shift) && wantsLink ? link(at: event.position) : nil
        granularity = event.clickCount >= 3 ? .line : event.clickCount == 2 ? .word : .character
        let here = unit(at: position(at: event.position, nearestBoundary: true))
        if event.modifiers.contains(.shift), anchor != nil {
            head = here
        } else {
            anchor = here
            head = here
        }
        isSelecting = true
        dragPoint = event.position
        reload()
        return true
    }

    fileprivate func listPointerMoved(_ event: PointerEvent) -> Bool {
        guard isSelecting else { return true }
        dragPoint = event.position
        extendSelection()
        if dragDistance != 0 { requestAnimationTick() }
        return true
    }

    fileprivate func listPointerUp(_ event: PointerEvent) -> Bool {
        guard isSelecting else { return true }
        isSelecting = false
        if let link = pressedLink, selectionRange == nil { open(link) }
        pressedLink = nil
        return true
    }

    private func extendSelection() {
        let next = unit(at: position(at: dragPoint, nearestBoundary: true))
        guard head.map({ $0.start != next.start || $0.end != next.end }) ?? true else { return }
        head = next
        reload()
    }

    /// How far the pointer is above or below the list while selecting.
    private var dragDistance: CGFloat {
        dragPoint.y < 0 ? dragPoint.y : max(0, dragPoint.y - list.bounds.height)
    }

    /// Scrolls while the selection is dragged past the top or bottom.
    fileprivate func autoscrollSelection(dt: Float) {
        guard isSelecting, dragDistance != 0 else { return }
        requestAnimationTick()
        _ = list.scroll(by: CGPoint(x: 0, y: max(-40, min(40, dragDistance)) * CGFloat(min(dt, 0.05)) * 14))
        extendSelection()
    }

    fileprivate func listHover(_ point: CGPoint?) {
        let found = point.flatMap { link(at: $0) }
        guard found != hoveredLink else { return }
        hoveredLink = found
        reload()
    }

    fileprivate func listCursor(at point: CGPoint) -> UICursor {
        listHover(point)
        return hoveredLink == nil || isSelecting ? .iBeam : .pointingHand
    }

    private func showMenu(at point: CGPoint) {
        let origin = list.absoluteFrame.origin
        let anchorPoint = CGPoint(x: origin.x + point.x, y: origin.y + point.y)
        let hasSelection = selectionRange != nil
        var items: [DropdownMenuOverlay.Item] = []
        if let link = link(at: point) {
            let title: String
            if case .web = resolve(link.target) { title = L("Open Link") } else { title = L("Open File") }
            items.append(.action(title: title) { [weak self] in self?.open(link) })
            if case .url(let text) = link.target {
                items.append(.action(title: L("Copy Link")) { [weak self] in
                    self?.resolvedInputHandler?.platform.clipboardString = text
                })
            }
            items.append(.separator)
        }
        items.append(.action(icon: .file, title: L("Copy"), shortcut: KeyHint.copyInTerminal, enabled: hasSelection) { [weak self] in
            self?.copySelection()
        })
        items.append(.action(title: L("Paste"), shortcut: KeyHint.pasteInTerminal, enabled: isRunning) { [weak self] in
            self?.paste()
        })
        items.append(.action(title: L("Select All"), shortcut: KeyHint.selectAllInTerminal) { [weak self] in self?.selectAll() })
        items.append(.separator)
        items.append(.action(icon: .trash, title: L("Clear")) { [weak self] in self?.clearOutput() })
        onShowMenu(anchorPoint, items)
    }
}

extension KeyHint {
    static var copyInTerminal: String {
        #if os(macOS)
        primary("c")
        #else
        of(.character("c"), [.control, .shift])
        #endif
    }
    static var pasteInTerminal: String {
        #if os(macOS)
        primary("v")
        #else
        of(.character("v"), [.control, .shift])
        #endif
    }
    static var selectAllInTerminal: String {
        #if os(macOS)
        primary("a")
        #else
        of(.character("a"), [.control, .shift])
        #endif
    }
}

/// The scrolling rows of a terminal. A mouse selects text and opens links here; only touch drags scroll.
private final class TerminalListWidget: VirtualListWidget {
    weak var owner: TerminalView?

    override func pointerDown(_ event: PointerEvent) -> Bool {
        guard event.kind != .touch, let owner else { return super.pointerDown(event) }
        return owner.listPointerDown(event)
    }

    override func pointerMoved(_ event: PointerEvent) -> Bool {
        guard event.kind != .touch, let owner else { return super.pointerMoved(event) }
        return owner.listPointerMoved(event)
    }

    override func pointerUp(_ event: PointerEvent) -> Bool {
        guard event.kind != .touch, let owner else { return super.pointerUp(event) }
        return owner.listPointerUp(event)
    }

    override var wantsHover: Bool { true }
    override func hoverMoved(to localPoint: CGPoint) { owner?.listHover(localPoint) }
    override func hoverEnded() { owner?.listHover(nil) }
    override func cursor(at localPoint: CGPoint) -> UICursor? { owner?.listCursor(at: localPoint) ?? .iBeam }
}

// MARK: - Find in the output

/// The search field over a terminal: Enter goes to the next match, Shift+Enter to the previous one,
/// Escape closes it and gives the keyboard back to the terminal.
final class TerminalFindField: TextField {
    var onStep: (Bool) -> Void = { _ in }
    var onClose: () -> Void = {}

    override var consumesEscapeKey: Bool { true }

    override func handleKey(_ event: KeyEvent) -> Bool {
        guard event.phase == .down else { return super.handleKey(event) }
        switch event.key {
        case .escape:
            onClose()
            return true
        case .return:
            onStep(!event.modifiers.contains(.shift))
            return true
        case .up, .down:
            onStep(event.key == .down)
            return true
        default:
            return super.handleKey(event)
        }
    }
}
