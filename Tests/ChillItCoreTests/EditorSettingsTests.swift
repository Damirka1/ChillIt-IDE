import ChillItCore
import Foundation
import Testing

struct EditorSettingsTests {
    @Test
    func roundTripsThroughJSON() {
        let settings = EditorSettings(fontSize: 15, tabWidth: 2, rightMargin: nil, showIndentGuides: false, autoSave: .afterDelay)
        #expect(EditorSettings.load(from: settings.encoded()) == settings)
    }

    @Test
    func missingOrBrokenStoreGivesDefaults() {
        #expect(EditorSettings.load(from: nil) == EditorSettings())
        #expect(EditorSettings.load(from: Data("not json".utf8)) == EditorSettings())
    }

    @Test
    func clampsOutOfRangeValues() {
        let json = #"{"fontSize": 99, "tabWidth": 3, "rightMargin": 5, "autoSave": "sometimes"}"#
        let settings = EditorSettings.load(from: Data(json.utf8))
        #expect(settings.fontSize == 24)
        #expect(settings.tabWidth == 4)
        #expect(settings.rightMargin == 120)
        #expect(settings.autoSave == .off)
        #expect(settings.showIndentGuides)
    }

    @Test
    func explicitNullHidesRightMargin() {
        let settings = EditorSettings.load(from: Data(#"{"rightMargin": null}"#.utf8))
        #expect(settings.rightMargin == nil)
    }

    @Test
    func lineHeightScalesWithFont() {
        #expect(EditorSettings(fontSize: 13).lineHeight == 22)
        #expect(EditorSettings(fontSize: 16).lineHeight == 27)
    }
}

struct EditorSettingsWrapTests {
    @Test
    func wrapSettingRoundTripsAndDefaultsOff() {
        var settings = EditorSettings()
        #expect(!settings.wrapLines)
        settings.wrapLines = true
        #expect(EditorSettings.load(from: settings.encoded()).wrapLines)
    }
}
