import Foundation
import Testing
@testable import ChillItCore

@Suite("DebugInlineValuesTests")
struct DebugInlineValuesTests {
    @Test func skipsStringsCommentsAndKeywords() {
        let line = #"let total = count + offset // count in comment; "secret" ignored"#
        let idents = DebugInlineValues.identifiers(in: line, language: .swift)
        #expect(idents == ["total", "count", "offset"])
    }

    @Test func skipsPythonHashCommentsAndSingleQuotedStrings() {
        let line = "result = items[idx] + 'idx' # items comment"
        let idents = DebugInlineValues.identifiers(in: line, language: .python)
        #expect(idents == ["result", "items", "idx"])
    }

    @Test func truncatesLongAndMultilineValues() {
        let long = String(repeating: "a", count: 80)
        let truncated = DebugInlineValues.truncate(long, limit: 20)
        #expect(truncated.count == 20)
        #expect(truncated.hasSuffix("…"))

        let multiline = "line1\n\tline2\r\nline3"
        #expect(DebugInlineValues.truncate(multiline) == "line1  line2 line3")
    }

    @Test func matchesVisibleLinesAndHighlightsChangedValues() {
        let lines = [
            "func demo() {",
            "    let count = 3",
            "    let msg = \"count\"",
            "    print(count, user)",
            "}"
        ]
        let vars = [
            DebugVariable(name: "count", value: "4", type: "Int", reference: 0),
            DebugVariable(name: "user", value: "{id: 42}", type: "User", reference: 1)
        ]
        let previous = ["count": "3", "user": "{id: 42}"]
        let result = DebugInlineValues.annotations(
            forLines: lines,
            lineRange: 1..<4,
            language: .swift,
            variables: vars,
            previousValues: previous
        )

        #expect(result[0] == nil)
        #expect(result[1] == [DebugInlineEntry(name: "count", value: "4", changed: true)])
        #expect(result[2] == nil) // "count" is inside a string literal
        #expect(result[3] == [
            DebugInlineEntry(name: "count", value: "4", changed: true),
            DebugInlineEntry(name: "user", value: "{id: 42}", changed: false)
        ])
    }

    @Test func inlineDebugValuesSettingDefaultsOnAndRoundTrips() throws {
        var settings = EditorSettings()
        #expect(settings.showInlineDebugValues == true)
        settings.showInlineDebugValues = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.showInlineDebugValues == false)
    }
}
