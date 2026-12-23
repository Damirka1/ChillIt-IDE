import Foundation

/// A terminal color: the default, one of 256 palette entries, or 24-bit RGB.
public enum TerminalColor: Sendable, Equatable, Hashable {
    case `default`
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public struct TerminalStyle: Sendable, Equatable, Hashable {
    public var foreground: TerminalColor = .default
    public var background: TerminalColor = .default
    public var bold = false
    public var inverse = false
    public var underline = false
    /// 1-based index into `TerminalScreen.hyperlinks` (OSC 8); 0 is no link.
    public var hyperlink: Int32 = 0

    public init() {}
}

public struct TerminalCell: Sendable, Equatable {
    public var character: Character
    public var style: TerminalStyle
    /// Set on the last cell of a line the text wrapped from, so the next line continues it.
    public var wraps = false
    public var width = Width.single

    public enum Width: UInt8, Sendable {
        case single
        /// The first of the two cells a CJK character or an emoji takes.
        case wide
        /// No character of its own: the second cell of a wide one, or a last column too narrow for it.
        case filler
    }

    public init(character: Character, style: TerminalStyle, width: Width = .single) {
        self.character = character
        self.style = style
        self.width = width
    }

    public static let blank = TerminalCell(character: " ", style: TerminalStyle())
}

/// Screen model for a VT/xterm-style terminal (the subset ConPTY and common
/// shells emit): printable text, CR/LF/BS/TAB, SGR colors, cursor movement,
/// erase, insert/delete lines and characters, scroll regions, the alternate
/// screen and OSC titles. Lines scrolled off the top go to `scrollback`.
public final class TerminalScreen {
    public private(set) var columns: Int
    public private(set) var rows: Int
    public private(set) var lines: [[TerminalCell]]
    public private(set) var scrollback: [[TerminalCell]] = []
    public private(set) var cursorRow = 0
    public private(set) var cursorColumn = 0
    public private(set) var cursorVisible = true
    /// The program wants to know pasted text from typed one (DECSET 2004).
    public private(set) var bracketedPaste = false
    public private(set) var title = ""
    public var maxScrollback = 5_000
    /// Targets of OSC 8 hyperlinks; cells refer to them by `TerminalStyle.hyperlink`.
    public private(set) var hyperlinks: [String] = []
    /// Lines dropped from the top of the scrollback so far. Adding it to an index gives a
    /// line number that stays the same while old lines are trimmed (see `absoluteLine`).
    public private(set) var droppedLines = 0
    private var hyperlinkIDs: [String: Int32] = [:]

    private var style = TerminalStyle()
    private var scrollTop = 0
    private var scrollBottom: Int
    private var savedCursor = (row: 0, column: 0)
    private var pendingWrap = false
    private var savedMainScreen: (lines: [[TerminalCell]], row: Int, column: Int)?

    // Parser state
    private enum State { case ground, escape, csi, osc, oscEscape, charset }
    private var state = State.ground
    private var params = ""
    private var oscText = ""
    private var utf8 = UTF8Decoder()

    public init(columns: Int = 80, rows: Int = 24) {
        self.columns = max(2, columns)
        self.rows = max(1, rows)
        scrollBottom = max(1, rows) - 1
        lines = Array(repeating: Array(repeating: .blank, count: max(2, columns)), count: max(1, rows))
    }

    /// Plain text of a screen line without trailing blanks.
    public func text(ofLine row: Int) -> String {
        Self.text(of: lines[row])
    }

    public static func text(of line: [TerminalCell]) -> String {
        String(characters(of: line).text)
    }

    /// The characters of a line without trailing blanks, and the column where each begins,
    /// followed by the column where the last one ends.
    public static func characters(of line: [TerminalCell]) -> (text: [Character], columns: [Int]) {
        var end = line.count
        while end > 0, line[end - 1].character == " ", end < 2 || line[end - 2].width != .wide { end -= 1 }
        var text: [Character] = [], columns: [Int] = []
        text.reserveCapacity(end)
        columns.reserveCapacity(end + 1)
        for column in 0..<end where line[column].width != .filler {
            text.append(line[column].character)
            columns.append(column)
        }
        return (text, columns + [end])
    }

    /// Widens a range of columns so that it does not cut a wide character in half.
    public static func wholeCharacters(_ range: Range<Int>, in line: [TerminalCell]) -> Range<Int> {
        func cuts(_ column: Int) -> Bool {
            column > 0 && column < line.count && line[column].width == .filler && line[column - 1].width == .wide
        }
        guard !range.isEmpty else { return range }
        return (cuts(range.lowerBound) ? range.lowerBound - 1 : range.lowerBound)
            ..< (cuts(range.upperBound) ? range.upperBound + 1 : range.upperBound)
    }

    public func resize(columns newColumns: Int, rows newRows: Int) {
        let newColumns = max(2, newColumns), newRows = max(1, newRows)
        guard newColumns != columns || newRows != rows else { return }
        columns = newColumns
        rows = newRows
        scrollTop = 0
        scrollBottom = rows - 1
        fitLines()
    }

    /// Gives the lines and the cursor the current size of the screen.
    private func fitLines() {
        for i in lines.indices {
            if lines[i].count < columns {
                lines[i] += Array(repeating: .blank, count: columns - lines[i].count)
            } else {
                lines[i].removeLast(lines[i].count - columns)
                if lines[i][columns - 1].width == .wide { lines[i][columns - 1] = .blank }
            }
        }
        if lines.count > rows {
            // Keep the cursor visible: move the top lines into the scrollback.
            let overflow = max(0, cursorRow - (rows - 1))
            for _ in 0..<overflow {
                let line = lines.removeFirst()
                if savedMainScreen == nil { pushScrollback(line) }
            }
            lines.removeLast(lines.count - rows)
            cursorRow -= overflow
        } else {
            lines += Array(repeating: Array(repeating: .blank, count: columns), count: rows - lines.count)
        }
        moveCursor(row: cursorRow, column: cursorColumn)
    }

    /// Puts the cursor on the screen, as near to the given cell as its size allows.
    private func moveCursor(row: Int, column: Int) {
        cursorRow = min(max(0, row), rows - 1)
        cursorColumn = min(max(0, column), columns - 1)
        pendingWrap = false
    }

    public func feed(_ data: Data) {
        for byte in data {
            if let scalar = utf8.decode(byte) { process(scalar) }
        }
    }

    public func feed(_ text: String) {
        for scalar in text.unicodeScalars { process(scalar) }
    }

    // MARK: - Parser

    private func process(_ scalar: Unicode.Scalar) {
        switch state {
        case .ground: ground(scalar)
        case .escape: escape(scalar)
        case .csi: csi(scalar)
        case .osc:
            if scalar == "\u{07}" { finishOSC() } else if scalar == "\u{1B}" { state = .oscEscape } else { oscText.unicodeScalars.append(scalar) }
        case .oscEscape:
            if scalar == "\\" { finishOSC() } else { state = .osc }
        case .charset:
            state = .ground
        }
    }

    private func ground(_ scalar: Unicode.Scalar) {
        switch scalar.value {
        case 0x1B: state = .escape
        case 0x0D: cursorColumn = 0; pendingWrap = false
        case 0x0A, 0x0B, 0x0C: lineFeed()
        case 0x08:
            pendingWrap = false
            if cursorColumn > 0 { cursorColumn -= 1 }
        case 0x09:
            pendingWrap = false
            cursorColumn = min(columns - 1, (cursorColumn / 8 + 1) * 8)
        case 0x07, 0x00, 0x7F: break
        case 0x00..<0x20: break
        default: put(scalar)
        }
    }

    private func escape(_ scalar: Unicode.Scalar) {
        state = .ground
        switch scalar {
        case "[": state = .csi; params = ""
        case "]": state = .osc; oscText = ""
        case "(", ")", "*", "+": state = .charset
        case "7": savedCursor = (cursorRow, cursorColumn)
        case "8": moveCursor(row: savedCursor.row, column: savedCursor.column)
        case "D": lineFeed()
        case "E": cursorColumn = 0; lineFeed()
        case "M": reverseLineFeed()
        case "c": reset()
        default: break
        }
    }

    private func csi(_ scalar: Unicode.Scalar) {
        if (0x30...0x3F).contains(scalar.value) || (0x20...0x2F).contains(scalar.value) {
            params.unicodeScalars.append(scalar)
            return
        }
        state = .ground
        let isPrivate = params.hasPrefix("?")
        let numbers = (isPrivate ? String(params.dropFirst()) : params)
            .split(separator: ";", omittingEmptySubsequences: false).map { Int($0) }
        func arg(_ index: Int, _ fallback: Int = 1) -> Int {
            guard index < numbers.count, let value = numbers[index], value > 0 else { return fallback }
            // Larger than any screen; more would only repeat scrolling or overflow the sums below.
            return min(value, 32_767)
        }
        // Moving or erasing cancels a pending wrap; colors and modes do not (xterm),
        // and ConPTY often changes color exactly when the cursor sits past the last column.
        if !"mhl".unicodeScalars.contains(scalar) { pendingWrap = false }
        switch scalar {
        case "A": cursorRow = max(scrollTopFor(cursorRow), cursorRow - arg(0))
        case "B": cursorRow = min(scrollBottomFor(cursorRow), cursorRow + arg(0))
        case "C": cursorColumn = min(columns - 1, cursorColumn + arg(0))
        case "D": cursorColumn = max(0, cursorColumn - arg(0))
        case "E": cursorRow = min(rows - 1, cursorRow + arg(0)); cursorColumn = 0
        case "F": cursorRow = max(0, cursorRow - arg(0)); cursorColumn = 0
        case "G", "`": cursorColumn = min(columns - 1, arg(0) - 1)
        case "d": cursorRow = min(rows - 1, arg(0) - 1)
        case "H", "f":
            cursorRow = min(rows - 1, arg(0) - 1)
            cursorColumn = min(columns - 1, arg(1) - 1)
        case "J": eraseDisplay(arg(0, 0))
        case "K": eraseLine(arg(0, 0))
        case "X":
            eraseCells(cursorColumn..<min(columns, cursorColumn + arg(0)))
        case "P":
            let n = min(arg(0), columns - cursorColumn)
            splitWideCharacters(at: cursorColumn..<cursorColumn + n)
            lines[cursorRow].removeSubrange(cursorColumn..<cursorColumn + n)
            lines[cursorRow] += Array(repeating: blankCell(), count: n)
        case "@":
            let n = min(arg(0), columns - cursorColumn)
            splitWideCharacters(at: cursorColumn..<cursorColumn)
            lines[cursorRow].insert(contentsOf: Array(repeating: blankCell(), count: n), at: cursorColumn)
            lines[cursorRow].removeLast(n)
            if lines[cursorRow][columns - 1].width == .wide { lines[cursorRow][columns - 1] = blankCell() }
        case "L": insertLines(arg(0))
        case "M": deleteLines(arg(0))
        case "S": for _ in 0..<arg(0) { scrollUp() }
        case "T": for _ in 0..<arg(0) { scrollDown() }
        case "r":
            let top = arg(0) - 1, bottom = min(arg(1, rows), rows) - 1
            if top < bottom {
                scrollTop = top
                scrollBottom = bottom
                cursorRow = 0
                cursorColumn = 0
            }
        case "s": savedCursor = (cursorRow, cursorColumn)
        case "u": moveCursor(row: savedCursor.row, column: savedCursor.column)
        case "m": selectGraphicRendition(numbers.map { $0 ?? 0 })
        case "h", "l":
            guard isPrivate else { break }
            let on = scalar == "h"
            for mode in numbers.compactMap({ $0 }) {
                switch mode {
                case 25: cursorVisible = on
                case 2004: bracketedPaste = on
                case 1049, 1047, 47: on ? enterAlternateScreen() : leaveAlternateScreen()
                default: break
                }
            }
        default: break
        }
    }

    private func finishOSC() {
        state = .ground
        // OSC 0 / 2: window title.
        if let separator = oscText.firstIndex(of: ";") {
            let code = oscText[..<separator]
            if code == "0" || code == "2" { title = String(oscText[oscText.index(after: separator)...]) }
        }
        // OSC 8 ; params ; URI: the text that follows links to URI; an empty URI ends the link.
        let parts = oscText.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count == 3, parts[0] == "8" {
            let uri = String(parts[2])
            if uri.isEmpty {
                style.hyperlink = 0
            } else if let id = hyperlinkIDs[uri] {
                style.hyperlink = id
            } else if hyperlinks.count < 10_000 {
                hyperlinks.append(uri)
                let id = Int32(hyperlinks.count)
                hyperlinkIDs[uri] = id
                style.hyperlink = id
            }
        }
    }

    private func selectGraphicRendition(_ codes: [Int]) {
        let codes = codes.isEmpty ? [0] : codes
        var i = 0
        while i < codes.count {
            let code = codes[i]
            switch code {
            case 0: style = TerminalStyle()
            case 1: style.bold = true
            case 4: style.underline = true
            case 7: style.inverse = true
            case 22: style.bold = false
            case 24: style.underline = false
            case 27: style.inverse = false
            case 30...37: style.foreground = .indexed(UInt8(code - 30))
            case 39: style.foreground = .default
            case 40...47: style.background = .indexed(UInt8(code - 40))
            case 49: style.background = .default
            case 90...97: style.foreground = .indexed(UInt8(code - 90 + 8))
            case 100...107: style.background = .indexed(UInt8(code - 100 + 8))
            case 38, 48:
                var color: TerminalColor?
                if i + 2 < codes.count, codes[i + 1] == 5 {
                    color = .indexed(UInt8(clamping: codes[i + 2]))
                    i += 2
                } else if i + 4 < codes.count, codes[i + 1] == 2 {
                    color = .rgb(UInt8(clamping: codes[i + 2]), UInt8(clamping: codes[i + 3]), UInt8(clamping: codes[i + 4]))
                    i += 4
                }
                if let color {
                    if code == 38 { style.foreground = color } else { style.background = color }
                }
            default: break
            }
            i += 1
        }
    }

    // MARK: - Screen operations

    private func blankCell() -> TerminalCell {
        var blankStyle = TerminalStyle()
        blankStyle.background = style.background
        return TerminalCell(character: " ", style: blankStyle)
    }

    private func put(_ scalar: Unicode.Scalar) {
        let width = Self.columns(of: scalar)
        guard width > 0 else { return joinToPrevious(scalar) }
        if !pendingWrap, width == 2, cursorColumn == columns - 1 {
            // No room for both halves: the character goes to the next line.
            eraseCells(cursorColumn..<columns)
            lines[cursorRow][cursorColumn].width = .filler
            pendingWrap = true
        }
        if pendingWrap {
            lines[cursorRow][columns - 1].wraps = true
            cursorColumn = 0
            lineFeed()
            pendingWrap = false
        }
        splitWideCharacters(at: cursorColumn..<cursorColumn + width)
        lines[cursorRow][cursorColumn] = TerminalCell(character: Character(scalar), style: style, width: width == 2 ? .wide : .single)
        if width == 2 {
            lines[cursorRow][cursorColumn + 1] = TerminalCell(character: " ", style: style, width: .filler)
        }
        if cursorColumn + width >= columns {
            cursorColumn = columns - 1
            pendingWrap = true
        } else {
            cursorColumn += width
        }
    }

    /// Adds an accent, a variation selector or a joiner to the character before the cursor.
    private func joinToPrevious(_ scalar: Unicode.Scalar) {
        var column = pendingWrap ? columns - 1 : cursorColumn - 1
        if column > 0, lines[cursorRow][column].width == .filler { column -= 1 }
        guard column >= 0 else { return }
        var scalars = lines[cursorRow][column].character.unicodeScalars
        scalars.append(scalar)
        let joined = String(scalars)
        // A real character has a few marks; the limit is against garbage.
        if joined.count == 1, scalars.count <= 16 { lines[cursorRow][column].character = Character(joined) }
    }

    /// Blanks the halves of wide characters that stay outside when these cells of the cursor's line change.
    private func splitWideCharacters(at range: Range<Int>) {
        for column in [range.lowerBound, range.upperBound] where column > 0 && column < columns {
            guard lines[cursorRow][column].width == .filler, lines[cursorRow][column - 1].width == .wide else { continue }
            for half in [column - 1, column] {
                lines[cursorRow][half].character = " "
                lines[cursorRow][half].width = .single
            }
        }
    }

    private func eraseCells(_ range: Range<Int>) {
        splitWideCharacters(at: range)
        for column in range { lines[cursorRow][column] = blankCell() }
    }

    /// How many cells a character takes, as `wcwidth` and the Windows console count them.
    static func columns(of scalar: Unicode.Scalar) -> Int {
        let value = scalar.value
        guard value >= 0x300 else { return 1 }
        // Vowels and finals that join the Hangul consonant before them.
        if (0x1160...0x11FF).contains(value) { return 0 }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        guard value >= 0x1100 else { return 1 }
        // The letters flags are made of: one cell each, two for a flag.
        if (0x1F1E6...0x1F1FF).contains(value) { return 1 }
        return wideRanges.contains { $0.contains(value) } || scalar.properties.isEmojiPresentation ? 2 : 1
    }

    /// East Asian Wide and Fullwidth characters; emoji are told by their own property.
    private static let wideRanges: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x2329...0x232A, 0x2E80...0x303E, 0x3041...0xA4C6, 0xA960...0xA97C, 0xAC00...0xD7A3,
        0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6B, 0xFF01...0xFF60, 0xFFE0...0xFFE6,
        0x16FE0...0x18D08, 0x1AFF0...0x1B2FB, 0x1F200...0x1F265, 0x20000...0x3FFFD
    ]

    private func scrollTopFor(_ row: Int) -> Int { row >= scrollTop && row <= scrollBottom ? scrollTop : 0 }
    private func scrollBottomFor(_ row: Int) -> Int { row >= scrollTop && row <= scrollBottom ? scrollBottom : rows - 1 }

    private func lineFeed() {
        pendingWrap = false
        if cursorRow == scrollBottom {
            scrollUp()
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    private func reverseLineFeed() {
        if cursorRow == scrollTop { scrollDown() } else if cursorRow > 0 { cursorRow -= 1 }
    }

    private func scrollUp() {
        let removed = lines.remove(at: scrollTop)
        // Only a full-screen scroll on the main screen feeds the scrollback.
        if scrollTop == 0 && savedMainScreen == nil { pushScrollback(removed) }
        lines.insert(Array(repeating: blankCell(), count: columns), at: scrollBottom)
    }

    private func scrollDown() {
        lines.remove(at: scrollBottom)
        lines.insert(Array(repeating: blankCell(), count: columns), at: scrollTop)
    }

    private func pushScrollback(_ line: [TerminalCell]) {
        scrollback.append(line)
        if scrollback.count > maxScrollback {
            droppedLines += scrollback.count - maxScrollback
            scrollback.removeFirst(scrollback.count - maxScrollback)
        }
    }

    private func insertLines(_ count: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom else { return }
        for _ in 0..<min(count, scrollBottom - cursorRow + 1) {
            lines.remove(at: scrollBottom)
            lines.insert(Array(repeating: blankCell(), count: columns), at: cursorRow)
        }
    }

    private func deleteLines(_ count: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom else { return }
        for _ in 0..<min(count, scrollBottom - cursorRow + 1) {
            lines.remove(at: cursorRow)
            lines.insert(Array(repeating: blankCell(), count: columns), at: scrollBottom)
        }
    }

    private func eraseLine(_ mode: Int) {
        let range: Range<Int>
        switch mode {
        case 1: range = 0..<min(columns, cursorColumn + 1)
        case 2: range = 0..<columns
        default: range = cursorColumn..<columns
        }
        eraseCells(range)
    }

    private func eraseDisplay(_ mode: Int) {
        switch mode {
        case 1:
            for r in 0..<cursorRow { lines[r] = Array(repeating: blankCell(), count: columns) }
            eraseLine(1)
        case 2:
            for r in 0..<rows { lines[r] = Array(repeating: blankCell(), count: columns) }
        case 3:
            droppedLines += scrollback.count
            scrollback.removeAll()
        default:
            eraseLine(0)
            for r in (cursorRow + 1)..<max(cursorRow + 1, rows) { lines[r] = Array(repeating: blankCell(), count: columns) }
        }
    }

    private func enterAlternateScreen() {
        guard savedMainScreen == nil else { return }
        savedMainScreen = (lines, cursorRow, cursorColumn)
        lines = Array(repeating: Array(repeating: .blank, count: columns), count: rows)
        cursorRow = 0
        cursorColumn = 0
    }

    private func leaveAlternateScreen() {
        guard let saved = savedMainScreen else { return }
        savedMainScreen = nil
        lines = saved.lines
        cursorRow = saved.row
        cursorColumn = saved.column
        // The window may have changed its size since.
        fitLines()
    }

    /// What to send for pasted text. With the marks a shell inserts several lines without running
    /// them one by one, and the text cannot end the paste by itself.
    public func pasted(_ text: String) -> String {
        let body = text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        return bracketedPaste ? "\u{1B}[200~" + body.replacingOccurrences(of: "\u{1B}", with: "") + "\u{1B}[201~" : body
    }

    private func reset() {
        bracketedPaste = false
        style = TerminalStyle()
        lines = Array(repeating: Array(repeating: .blank, count: columns), count: rows)
        cursorRow = 0
        cursorColumn = 0
        scrollTop = 0
        scrollBottom = rows - 1
        cursorVisible = true
        savedMainScreen = nil
    }
}

/// Incremental UTF-8 decoder: bytes may arrive split across reads.
private struct UTF8Decoder {
    private var buffer: [UInt8] = []
    private var expected = 0

    mutating func decode(_ byte: UInt8) -> Unicode.Scalar? {
        if expected == 0 {
            switch byte {
            case 0x00..<0x80: return Unicode.Scalar(byte)
            case 0xC0..<0xE0: expected = 1
            case 0xE0..<0xF0: expected = 2
            case 0xF0..<0xF8: expected = 3
            default: return "\u{FFFD}"
            }
            buffer = [byte]
            return nil
        }
        guard byte & 0xC0 == 0x80 else {
            expected = 0
            buffer = []
            return decode(byte)
        }
        buffer.append(byte)
        expected -= 1
        guard expected == 0 else { return nil }
        defer { buffer = [] }
        return String(decoding: buffer, as: UTF8.self).unicodeScalars.first
    }
}
