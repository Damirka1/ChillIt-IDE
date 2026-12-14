import ChillItCore
import Foundation
import Testing

struct SyntaxColorsTests {
    @Test(arguments: SourceLanguage.allCases)
    func overridesRoundTripForEveryLanguage(_ language: SourceLanguage) {
        var settings = EditorSettings()
        for (index, role) in SyntaxRole.allCases.enumerated() {
            settings.syntaxColors[role, nil, false] = 0x123456
            settings.syntaxColors[role, language, false] = UInt32(index)
            settings.syntaxColors[role, language, true] = 0xFFFFFF
        }
        var loaded = EditorSettings.load(from: settings.encoded()).syntaxColors
        #expect(loaded == settings.syntaxColors)
        for (index, role) in SyntaxRole.allCases.enumerated() {
            #expect(loaded.resolved(role, language: language, dark: false) == UInt32(index))
        }
        loaded.reset(language: language, dark: false)
        for role in SyntaxRole.allCases {
            #expect(loaded.resolved(role, language: language, dark: false) == 0x123456)
            #expect(loaded.resolved(role, language: language, dark: true) == 0xFFFFFF)
        }
    }

    @Test func resettingSharedColorsKeepsLocalOverrides() {
        var colors = SyntaxColors()
        colors[.keyword, nil, true] = 0xFF9900
        colors[.keyword, .python, true] = 0x55AAFF
        #expect(colors.resolved(.keyword, language: .swift, dark: true) == 0xFF9900)
        colors.reset(language: nil, dark: true)
        #expect(colors.resolved(.keyword, language: .python, dark: true) == 0x55AAFF)
        #expect(colors.resolved(.keyword, language: .swift, dark: true) == nil)
        #expect(colors.resolved(.keyword, language: .python, dark: false) == nil)
    }

    @Test func missingOrInvalidColorsKeepOtherPreferences() {
        for json in [#"{"fontSize":16}"#, #"{"fontSize":16,"syntaxColors":"invalid"}"#,
                     #"{"fontSize":16,"syntaxColors":{"values":{"light.json.property":16777216}}}"#] {
            let settings = EditorSettings.load(from: Data(json.utf8))
            #expect(settings.fontSize == 16)
            #expect(settings.syntaxColors.resolved(.property, language: .json, dark: false) == nil)
        }
    }
}
