import ChillItCore
import Foundation
import Testing

@Suite("MinimapSectionsTests")
struct MinimapSectionsTests {
    @Test func extractsMarkRegionsAndSyntaxDeclarations() {
        let lines = [
            "// MARK: - Networking",
            "public final class ApiClient {",
            "    func fetchUsers() {}",
            "}",
            "#region Helpers",
            "struct Response {}"
        ]
        let sections = MinimapSections.extract(lines: lines, language: .swift)
        #expect(sections == [
            MinimapSection(line: 0, title: "Networking", kind: .mark),
            MinimapSection(line: 1, title: "ApiClient", kind: .type),
            MinimapSection(line: 2, title: "fetchUsers", kind: .function),
            MinimapSection(line: 4, title: "Helpers", kind: .mark),
            MinimapSection(line: 5, title: "Response", kind: .type),
        ])
    }

    @Test func prefersLSPSymbolsWhileKeepingMarks() {
        let lines = [
            "// MARK: - Model",
            "class User {}",
            "func load() {}"
        ]
        let lsp = [
            LSPSymbol(name: "User", detail: nil, kind: 5, line: 1, endLine: 1, character: 6, depth: 0),
            LSPSymbol(name: "load", detail: nil, kind: 12, line: 2, endLine: 2, character: 5, depth: 0),
        ]
        let sections = MinimapSections.extract(lines: lines, language: .swift, lspSymbols: lsp)
        #expect(sections.map(\.title) == ["Model", "User", "load"])
        #expect(sections.map(\.kind) == [.mark, .type, .function])
    }

    @Test func showMinimapSettingDefaultsOnAndRoundTrips() throws {
        var settings = EditorSettings()
        #expect(settings.showMinimap == true)
        settings.showMinimap = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.showMinimap == false)
    }
}
