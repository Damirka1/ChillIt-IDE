@testable import ChillItCore
import Foundation
import Testing

struct TerminalScreenTests {
    @Test
    func printsWrapsAndScrollsIntoScrollback() {
        let screen = TerminalScreen(columns: 5, rows: 2)
        screen.feed("abcdefg\r\nxy")
        #expect(screen.scrollback.map(TerminalScreen.text(of:)) == ["abcde"])
        #expect(screen.text(ofLine: 0) == "fg")
        #expect(screen.text(ofLine: 1) == "xy")
        #expect(screen.cursorRow == 1)
        #expect(screen.cursorColumn == 2)
    }

    @Test
    func cursorMovementAndErase() {
        let screen = TerminalScreen(columns: 10, rows: 3)
        screen.feed("hello\r\nworld")
        screen.feed("\u{1B}[1;3H")        // row 1, column 3
        screen.feed("\u{1B}[K")           // erase to end of line
        #expect(screen.text(ofLine: 0) == "he")
        screen.feed("\u{1B}[2J\u{1B}[H")   // clear screen, home
        #expect((0..<3).allSatisfy { screen.text(ofLine: $0).isEmpty })
        #expect(screen.cursorRow == 0 && screen.cursorColumn == 0)
        screen.feed("abc\u{08}\u{08}X")
        #expect(screen.text(ofLine: 0) == "aXc")
    }

    @Test
    func colorsFromSGR() {
        let screen = TerminalScreen(columns: 20, rows: 1)
        screen.feed("\u{1B}[1;31mE\u{1B}[0m \u{1B}[38;5;208mO\u{1B}[38;2;1;2;3mR\u{1B}[92mG\u{1B}[39mN")
        let cells = screen.lines[0]
        #expect(cells[0].style.foreground == .indexed(1) && cells[0].style.bold)
        #expect(cells[1].style == TerminalStyle())
        #expect(cells[2].style.foreground == .indexed(208))
        #expect(cells[3].style.foreground == .rgb(1, 2, 3))
        #expect(cells[4].style.foreground == .indexed(10))
        #expect(cells[5].style.foreground == .default)
    }

    @Test
    func insertDeleteCharactersAndLines() {
        let screen = TerminalScreen(columns: 6, rows: 3)
        screen.feed("abcdef\r\n123\r\nxyz")
        screen.feed("\u{1B}[1;2H\u{1B}[2P")          // delete "bc"
        #expect(screen.text(ofLine: 0) == "adef")
        screen.feed("\u{1B}[1@")                      // insert one blank at column 2
        #expect(screen.text(ofLine: 0) == "a def")
        screen.feed("\u{1B}[2;1H\u{1B}[1M")           // delete line 2
        #expect(screen.text(ofLine: 1) == "xyz")
        screen.feed("\u{1B}[1L")                      // insert a line at row 2
        #expect(screen.text(ofLine: 1).isEmpty && screen.text(ofLine: 2) == "xyz")
    }

    /// A color change at the right margin must not cancel the pending wrap
    /// (recorded from ConPTY + PSReadLine: "git log --oneline" wrapping).
    @Test
    func colorChangeKeepsPendingWrap() {
        let screen = TerminalScreen(columns: 8, rows: 3)
        screen.feed("git log \u{1B}[90m--one")
        #expect(screen.text(ofLine: 0) == "git log")
        #expect(screen.lines[0][7].character == " ")
        #expect(screen.text(ofLine: 1) == "--one")
    }

    @Test
    func alternateScreenRestoresMainScreen() {
        let screen = TerminalScreen(columns: 8, rows: 2)
        screen.feed("prompt>")
        screen.feed("\u{1B}[?1049h\u{1B}[Hvim")
        #expect(screen.text(ofLine: 0) == "vim")
        screen.feed("\u{1B}[?1049l")
        #expect(screen.text(ofLine: 0) == "prompt>")
        screen.feed("\u{1B}[?25l")
        #expect(!screen.cursorVisible)
    }

    @Test
    func titleAndSplitUTF8() {
        let screen = TerminalScreen(columns: 10, rows: 1)
        screen.feed("\u{1B}]0;Windows PowerShell\u{07}")
        #expect(screen.title == "Windows PowerShell")
        let bytes = Array("привет".utf8)
        screen.feed(Data(bytes[0..<3]))
        screen.feed(Data(bytes[3...]))
        #expect(screen.text(ofLine: 0) == "привет")
    }

    @Test
    func resizeKeepsCursorLineVisible() {
        let screen = TerminalScreen(columns: 4, rows: 4)
        screen.feed("1\r\n2\r\n3\r\n4")
        screen.resize(columns: 6, rows: 2)
        #expect(screen.text(ofLine: 0) == "3" && screen.text(ofLine: 1) == "4")
        #expect(screen.scrollback.map(TerminalScreen.text(of:)) == ["1", "2"])
        #expect(screen.lines[0].count == 6)
    }

    /// Leaving vim or less after the window was resized used to restore lines of the old size.
    @Test(arguments: [(4, 2), (30, 8), (4, 8), (30, 2)])
    func leavesTheAlternateScreenAtItsNewSize(columns: Int, rows: Int) {
        let screen = TerminalScreen(columns: 10, rows: 4)
        screen.feed("one\r\ntwo\r\nthree\r\nfour")
        screen.feed("\u{1B}[?1049h" + "editor")
        screen.resize(columns: columns, rows: rows)
        #expect(screen.scrollback.isEmpty)
        screen.feed("\u{1B}[?1049l")
        #expect(screen.lines.count == rows && screen.lines.allSatisfy { $0.count == columns })
        #expect(screen.text(ofLine: screen.cursorRow) == "four")
        #expect(screen.scrollback.map(TerminalScreen.text(of:)) == (rows == 2 ? ["one", "two"] : []))
        screen.feed("!\r\n\u{1B}[99;99Hx")
        #expect(screen.lines.count == rows && screen.lines.allSatisfy { $0.count == columns })
    }

    @Test(arguments: [("\u{1B}7", "\u{1B}8"), ("\u{1B}[s", "\u{1B}[u")])
    func restoresTheCursorInsideASmallerScreen(save: String, restore: String) {
        let screen = TerminalScreen(columns: 20, rows: 10)
        screen.feed("\u{1B}[10;20H" + save)
        screen.resize(columns: 8, rows: 3)
        screen.feed(restore + "x")
        #expect(screen.cursorRow == 2 && screen.cursorColumn == 7)
        #expect(screen.lines[2][7].character == "x")
    }

    @Test
    func hugeArgumentsStayOnTheScreen() {
        let screen = TerminalScreen(columns: 8, rows: 3)
        for command in "ABCDEFGHLMPSTXd@" { screen.feed("\u{1B}[9223372036854775807;9223372036854775807\(command)") }
        screen.feed("\u{1B}[2;99r\u{1B}[3;1H\nend")
        #expect(screen.lines.count == 3 && screen.lines.allSatisfy { $0.count == 8 })
        #expect(screen.text(ofLine: 2) == "end")
    }

    @Test
    func wideCharactersTakeTwoCells() {
        let screen = TerminalScreen(columns: 10, rows: 2)
        screen.feed("日本 ok😀")
        #expect(screen.cursorColumn == 9)
        #expect(screen.text(ofLine: 0) == "日本 ok😀")
        #expect(screen.lines[0].map(\.width) == [.wide, .filler, .wide, .filler, .single, .single, .single, .wide, .filler, .single])
        // One column is left: the next wide character goes to the next line whole.
        screen.feed("語")
        #expect(screen.text(ofLine: 1) == "語" && screen.cursorRow == 1 && screen.cursorColumn == 2)
        #expect(screen.allText == "日本 ok😀語")
    }

    @Test
    func overwritingHalfOfAWideCharacterRemovesIt() {
        let screen = TerminalScreen(columns: 8, rows: 1)
        func result(_ commands: String) -> String {
            screen.feed("\u{1B}[2J\u{1B}[H日本語" + commands)
            return screen.text(ofLine: 0)
        }
        #expect(result("\u{1B}[2Gx") == " x本語")
        #expect(result("\u{1B}[3Gx") == "日x 語")
        #expect(result("\u{1B}[4G\u{1B}[K") == "日")
        #expect(result("\u{1B}[2G\u{1B}[P") == " 本語")
        #expect(result("\u{1B}[1G\u{1B}[3@") == "   日本")
        #expect(result("\u{1B}[2G語") == " 語 語")
        screen.feed("\u{1B}[2J\u{1B}[H日本語")
        screen.resize(columns: 5, rows: 1)
        #expect(screen.text(ofLine: 0) == "日本" && screen.lines[0].allSatisfy { $0.width != .wide || $0.character != " " })
    }

    @Test
    func marksJoinTheCharacterBeforeThem() {
        let screen = TerminalScreen(columns: 4, rows: 1)
        screen.feed("e\u{301}日\u{FE0F}n\u{303}")
        #expect(screen.lines[0].map(\.character) == ["e\u{301}", "日\u{FE0F}", " ", "n\u{303}"])
        screen.feed("\r\u{301}")
        #expect(screen.lines[0][0].character == "e\u{301}")
        #expect(["й", "ё", "→", "│", "™"].map { TerminalScreen.columns(of: Unicode.Scalar($0)!) } == [1, 1, 1, 1, 1])
        #expect(["한", "！", "⚡", "🚀", "𠀀"].map { TerminalScreen.columns(of: Unicode.Scalar($0)!) } == [2, 2, 2, 2, 2])
    }

    @Test func marksPastedTextWhenAsked() {
        let screen = TerminalScreen(columns: 10, rows: 3)
        #expect(screen.pasted("a\r\nb\n") == "a\rb\r")
        screen.feed("\u{1B}[?2004h")
        #expect(screen.pasted("a\nb") == "\u{1B}[200~a\rb\u{1B}[201~")
        // Text cannot end the paste and go on as typed commands.
        #expect(screen.pasted("a\u{1B}[201~rm") == "\u{1B}[200~a[201~rm\u{1B}[201~")
        screen.feed("\u{1B}[?2004l")
        #expect(screen.pasted("a") == "a")
    }
}
