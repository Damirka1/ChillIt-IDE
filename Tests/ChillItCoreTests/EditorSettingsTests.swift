import ChillItCore
import Foundation
import Testing

struct EditorSettingsTests {
    @Test
    func roundTripsThroughJSON() {
        var settings = EditorSettings(fontSize: 15, tabWidth: 2, rightMargin: nil, showIndentGuides: false, autoSave: .afterDelay)
        settings.showUsageCounts = false
        settings.rainbowBrackets = false
        settings.highlightBracketPair = false
        settings.highlightOccurrences = false
        settings.highlightTasks = false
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
        #expect(settings.showUsageCounts)
        #expect(settings.rainbowBrackets && settings.highlightBracketPair && settings.highlightOccurrences && settings.highlightTasks)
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

struct EditorSettingsCategoriesTests {
    @Test
    func olderStoresKeepDefaultsForNewSettings() {
        let old = Data(#"{"fontSize":15,"tabWidth":2,"rightMargin":null,"showIndentGuides":false,"autoSave":"onSwitch"}"#.utf8)
        let settings = EditorSettings.load(from: old)
        #expect(settings.fontSize == 15 && settings.rightMargin == nil && settings.autoSave == .onSwitch)
        #expect(settings.showLineNumbers && settings.saveBeforeRun && settings.terminalFontSize == 13)
        #expect(settings.excludedFolders == EditorSettings.defaultExcludedFolders)
    }

    @Test
    func roundTripsEveryField() {
        var settings = EditorSettings()
        settings.lineSpacing = .relaxed
        settings.highlightCurrentLine = false
        settings.autoSaveDelay = 5
        settings.terminalShell = "/bin/bash"
        settings.disabledLanguageServers = ["kotlin"]
        settings.excludedFolders = ["dist"]
        settings.nugetPanel = .show
        settings.gitPanels = .hide
        settings.showDebugPanelButton = false
        settings.showTestsPanelButton = false
        settings.showProblemsPanelButton = false
        settings.showTerminalPanelButton = false
        settings.showRunPanelButton = false
        settings.showStructurePanelButton = false
        settings.showMonitoringPanelButton = false
        settings.showNotificationsPanelButton = false
        settings.checksForUpdates = false
        #expect(EditorSettings.load(from: settings.encoded()) == settings)
    }

    @Test
    func viewVisibilityDefaultsAndAutoRules() {
        let defaults = EditorSettings()
        #expect(defaults.nugetPanel == .auto)
        #expect(defaults.gitPanels == .auto)
        #expect(defaults.showDebugPanelButton)
        #expect(defaults.showTestsPanelButton)
        #expect(defaults.showProblemsPanelButton)
        #expect(defaults.showTerminalPanelButton)
        #expect(defaults.showRunPanelButton)
        #expect(defaults.showStructurePanelButton)
        #expect(defaults.showMonitoringPanelButton)
        #expect(defaults.showNotificationsPanelButton)
        #expect(defaults.checksForUpdates)

        #expect(defaults.isNuGetVisible(in: [.dotnet]))
        #expect(!defaults.isNuGetVisible(in: [.swift]))
        #expect(defaults.isGitVisible(in: [.git]))
        #expect(!defaults.isGitVisible(in: [.swift]))

        #expect(defaults.isAndroidVisible(hasAndroidModule: true) && !defaults.isAndroidVisible(hasAndroidModule: false))

        var custom = defaults
        custom.androidPanels = .show
        #expect(custom.isAndroidVisible(hasAndroidModule: false))
        custom.nugetPanel = .show
        custom.gitPanels = .hide
        #expect(custom.isNuGetVisible(in: [.swift]))
        #expect(!custom.isGitVisible(in: [.git]))
    }

    @Test
    func normalizesUnsupportedValues() {
        var settings = EditorSettings()
        settings.autoSaveDelay = 3
        settings.terminalFontSize = 99
        settings.excludedFolders = [" dist ", "", "a/b", "dist"]
        settings.disabledLanguageServers = ["cobol", "python", "python"]
        settings.normalize()
        #expect(settings.autoSaveDelay == 1)
        #expect(settings.terminalFontSize == EditorSettings.terminalFontSizes.upperBound)
        #expect(settings.excludedFolders == ["dist"])
        #expect(settings.disabledLanguageServers == ["python"])
    }

    @Test
    func cAndCppShareTheirServerSwitch() {
        var settings = EditorSettings()
        settings.disabledLanguageServers = ["cpp"]
        #expect(!settings.languageServerEnabled("c") && !settings.languageServerEnabled("cpp"))
        #expect(settings.languageServerEnabled("swift"))
    }

    @Test
    func lineSpacingScalesWithFontSize() {
        var settings = EditorSettings(fontSize: 20)
        settings.lineSpacing = .compact
        #expect(settings.lineHeight == 29)
    }

    @Test
    func saveCleanUpsKeepLineEndings() {
        var settings = EditorSettings()
        #expect(settings.preparedForSave("a  \n") == "a  \n")
        settings.trimTrailingWhitespace = true
        settings.ensureFinalNewline = true
        #expect(settings.preparedForSave("a \t\nb  ") == "a\nb\n")
        #expect(settings.preparedForSave("a \r\nb") == "a\r\nb\r\n")
        #expect(settings.preparedForSave("") == "")
    }
}

struct WorkspaceIndexExclusionTests {
    @Test
    func skipsConfiguredFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-exclude-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in ["src", "dist", "build"] {
            let dir = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: dir.appendingPathComponent("f.txt"))
        }
        let paths = Set(WorkspaceFileIndex.build(root: root, excluding: ["dist"]).entries.map(\.relativePath))
        #expect(paths == ["src/f.txt", "build/f.txt"])
    }
}
