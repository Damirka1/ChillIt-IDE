import Foundation
import Testing
@testable import ChillItCore

@Suite("InlayHintsTests")
struct InlayHintsTests {
    @Test func parsesStringLabelAndPadding() {
        let json: JSONValue = [
            "position": ["line": 4, "character": 10],
            "label": ": Int",
            "kind": 1,
            "paddingLeft": false,
            "paddingRight": true
        ]
        let hint = LSPInlayHint.parse(json)
        #expect(hint == LSPInlayHint(
            line: 4,
            character: 10,
            label: ": Int",
            kind: .type,
            paddingLeft: false,
            paddingRight: true
        ))
    }

    @Test func parsesLabelPartsArray() {
        let json: JSONValue = [
            "position": ["line": 2, "character": 8],
            "label": [
                ["value": "timeout"],
                ["value": ":"]
            ],
            "kind": 2,
            "paddingRight": true
        ]
        let hint = LSPInlayHint.parse(json)
        #expect(hint == LSPInlayHint(
            line: 2,
            character: 8,
            label: "timeout:",
            kind: .parameter,
            paddingLeft: false,
            paddingRight: true
        ))
    }

    @Test func ignoresEmptyLabels() {
        let json: JSONValue = [
            "position": ["line": 0, "character": 0],
            "label": ""
        ]
        #expect(LSPInlayHint.parse(json) == nil)
    }

    @Test func inlayHintSettingsRoundTripAndDefaultOn() throws {
        var settings = EditorSettings()
        #expect(settings.showTypeInlayHints == true)
        #expect(settings.showParameterInlayHints == true)
        settings.showTypeInlayHints = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.showTypeInlayHints == false)
        #expect(decoded.showParameterInlayHints == true)
    }
}
