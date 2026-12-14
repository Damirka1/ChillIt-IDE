import Foundation
import Testing
@testable import ChillItCore

@Suite("StickyScopesTests")
struct StickyScopesTests {
    @Test func findsNestedSwiftBraceScopes() {
        let lines = [
            "struct Foo {",           // 0
            "    func bar() {",       // 1
            "        if true {",      // 2
            "            print(1)",   // 3
            "            print(2)",   // 4
            "            print(3)",   // 5
            "        }",              // 6
            "    }",                  // 7
            "}"                       // 8
        ]
        let scopes = StickyScopes.fromSyntax(lines: lines, language: .swift)
        #expect(scopes.contains(StickyScope(startLine: 0, endLine: 8, depth: 0)))
        #expect(scopes.contains(StickyScope(startLine: 1, endLine: 7, depth: 1)))
        #expect(scopes.contains(StickyScope(startLine: 2, endLine: 6, depth: 2)))

        let active = StickyScopes.activeLines(forTopLine: 3, scopes: scopes, maxLines: 5)
        #expect(active == [0, 1, 2])
    }

    @Test func findsPythonIndentationScopes() {
        let lines = [
            "class Service:",         // 0
            "    def process(self):", // 1
            "        for x in a:",    // 2
            "            do_a(x)",    // 3
            "            do_b(x)",    // 4
            "        return True"     // 5
        ]
        let scopes = StickyScopes.fromSyntax(lines: lines, language: .python)
        let activeAt3 = StickyScopes.activeLines(forTopLine: 3, scopes: scopes)
        #expect(activeAt3 == [0, 1, 2])

        let activeAt5 = StickyScopes.activeLines(forTopLine: 5, scopes: scopes)
        #expect(activeAt5 == [0, 1])
    }

    @Test func respectsMaxLinesLimit() {
        let scopes = (0..<8).map { i in StickyScope(startLine: i, endLine: 30 - i, depth: i) }
        let active = StickyScopes.activeLines(forTopLine: 12, scopes: scopes, maxLines: 5)
        #expect(active == [0, 1, 2, 3, 4])
    }

    @Test func convertsLSPSymbolsAndMergesWithSyntax() {
        let symbols = [
            LSPSymbol(name: "MyClass", detail: nil, kind: 5, line: 0, endLine: 20, character: 6, depth: 0),
            LSPSymbol(name: "run", detail: nil, kind: 6, line: 2, endLine: 18, character: 9, depth: 1),
            LSPSymbol(name: "x", detail: nil, kind: 13, line: 3, endLine: 3, character: 8, depth: 2)
        ]
        let symScopes = StickyScopes.fromSymbols(symbols)
        #expect(symScopes.count == 2)
        let syntax = [StickyScope(startLine: 5, endLine: 15, depth: 2)]
        let merged = StickyScopes.merge(symbols: symScopes, syntax: syntax)
        #expect(StickyScopes.activeLines(forTopLine: 8, scopes: merged) == [0, 2, 5])
    }

    @Test func stickyScrollSettingDefaultsOnAndRoundTrips() throws {
        var settings = EditorSettings()
        #expect(settings.stickyScroll == true)
        settings.stickyScroll = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.stickyScroll == false)
    }
}
