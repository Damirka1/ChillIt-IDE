import ChillItCore
import Foundation
import Testing

struct TerminalTextTests {
    private func pos(_ line: Int, _ column: Int) -> TerminalPosition { TerminalPosition(line: line, column: column) }

    @Test
    func copiesTextJoiningWrappedLines() {
        let screen = TerminalScreen(columns: 5, rows: 4)
        screen.feed("abcdefg\r\nxy  \r\nlast")
        // "abcde" wraps into "fg"; "xy" ends with blanks that are not copied.
        #expect(screen.text(from: pos(0, 0), to: pos(3, 5)) == "abcdefg\nxy\nlast")
        #expect(screen.text(from: pos(0, 3), to: pos(1, 1)) == "def")
        // Reversed ends give the same text.
        #expect(screen.text(from: pos(1, 1), to: pos(0, 3)) == "def")
        #expect(screen.allText == "abcdefg\nxy\nlast")
    }

    @Test
    func wordsIncludePathsAndStopAtDelimiters() {
        let screen = TerminalScreen(columns: 40, rows: 2)
        screen.feed("see (Sources/App/main.swift:12) now")
        #expect(screen.wordRange(at: pos(0, 10)) == 5..<30)
        #expect(screen.wordRange(at: pos(0, 4)) == 4..<5)
        #expect(screen.wordRange(at: pos(0, 1)) == 0..<3)
    }

    @Test
    func findsURLsWithoutTrailingPunctuation() {
        let links = TerminalLinkDetector.links(in: "Open https://example.com/a_(b)?x=1. or (http://x.org/path).")
        #expect(links.map(\.target) == [.url("https://example.com/a_(b)?x=1"), .url("http://x.org/path")])
    }

    @Test
    func findsCompilerLocations() {
        let windows = #"D:\Swift\ChillIt IDE\Sources\App\main.swift:12:5: error: oops"#
        #expect(TerminalLinkDetector.links(in: windows).map(\.target)
            == [.file(path: #"D:\Swift\ChillIt IDE\Sources\App\main.swift"#, line: 11, column: 4)])

        let unix = "/Users/me/app/File.swift:3: warning"
        #expect(TerminalLinkDetector.links(in: unix).map(\.target) == [.file(path: "/Users/me/app/File.swift", line: 2, column: nil)])

        let msvc = #"src\main.cpp(40,7): error C2065"#
        #expect(TerminalLinkDetector.links(in: msvc).map(\.target) == [.file(path: #"src\main.cpp"#, line: 39, column: 6)])

        let relative = "at Sources/App/View.swift and Package.swift"
        #expect(TerminalLinkDetector.links(in: relative).map(\.target) == [.file(path: "Sources/App/View.swift", line: nil, column: nil)])
    }

    @Test
    func ignoresVersionsAndPlainNames() {
        #expect(TerminalLinkDetector.links(in: "ChillIt v0.6.0 uses Swift 6.4.3 and example.com").isEmpty)
    }

    @Test
    func linkAcrossWrappedLines() throws {
        let screen = TerminalScreen(columns: 10, rows: 3)
        screen.feed("go https://a.io/xyz ok")
        // "go https:/" + "/a.io/xyz " + "ok"
        let link = try #require(screen.link(at: pos(1, 3)))
        #expect(link.target == .url("https://a.io/xyz"))
        #expect(link.start == pos(0, 3))
        #expect(link.end == pos(1, 9))
        #expect(screen.link(at: pos(2, 0)) == nil)
    }

    @Test
    func osc8Hyperlinks() throws {
        let screen = TerminalScreen(columns: 30, rows: 2)
        screen.feed("see \u{1B}]8;;https://docs.example/x\u{1B}\\the docs\u{1B}]8;;\u{07} here")
        #expect(screen.text(ofLine: 0) == "see the docs here")
        let link = try #require(screen.link(at: pos(0, 6)))
        #expect(link.target == .url("https://docs.example/x"))
        #expect(link.start == pos(0, 4))
        #expect(link.end == pos(0, 12))
        #expect(screen.link(at: pos(0, 13)) == nil)
    }

    @Test
    func findsEveryMatchIgnoringCase() {
        let screen = TerminalScreen(columns: 20, rows: 3)
        screen.feed("Error one\r\nok\r\nerror ERROR")
        let found = screen.matches(of: "error")
        #expect(found.map(\.start) == [pos(0, 0), pos(2, 0), pos(2, 6)])
        #expect(found.first?.end == pos(0, 5))
        #expect(screen.matches(of: "").isEmpty)
        #expect(screen.matches(of: "missing").isEmpty)
    }

    @Test
    func droppedLinesKeepAbsoluteNumbers() {
        let screen = TerminalScreen(columns: 5, rows: 1)
        screen.maxScrollback = 2
        screen.feed("a\r\nb\r\nc\r\nd")
        #expect(screen.scrollback.map(TerminalScreen.text(of:)) == ["b", "c"])
        #expect(screen.droppedLines == 1)
        #expect(screen.absoluteLine(0) == 1)
        #expect(screen.lineIndex(0) == -1)
    }

    @Test
    func columnsCountCellsAfterWideCharacters() throws {
        let screen = TerminalScreen(columns: 60, rows: 1)
        screen.feed("日本🇯🇵👩‍👧 src/main.swift:12 Ошибка")
        let start = try #require(screen.lines[0].firstIndex { $0.character == "s" })
        let link = try #require(screen.link(at: TerminalPosition(line: 0, column: start)))
        #expect(link.target == .file(path: "src/main.swift", line: 11, column: nil))
        #expect(link.start.column == start && link.end.column == start + 17)
        #expect(screen.link(at: TerminalPosition(line: 0, column: start - 1)) == nil)
        let match = try #require(screen.matches(of: "ошибка").first)
        #expect(match.start.column == start + 18 && match.end.column == start + 24)
        #expect(screen.text(from: match.start, to: match.end) == "Ошибка")
        // Half of a wide character selects all of it, a word includes both halves.
        #expect(screen.text(from: TerminalPosition(line: 0, column: 1), to: TerminalPosition(line: 0, column: 3)) == "日本")
        #expect(screen.wordRange(at: TerminalPosition(line: 0, column: 1)).lowerBound == 0)
    }
}
