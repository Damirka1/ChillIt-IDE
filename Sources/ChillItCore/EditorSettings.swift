import Foundation

/// User preferences for the editor and tools, persisted as JSON. Values are clamped on
/// load so a hand-edited or older store cannot put the IDE in a broken state.
public struct EditorSettings: Codable, Equatable, Sendable {
    public enum AutoSave: String, Codable, CaseIterable, Sendable {
        /// Save only on Ctrl+S.
        case off
        /// Save a document when you switch away from it (another tab, close, quit).
        case onSwitch
        /// Save shortly after typing stops.
        case afterDelay
    }

    public enum PanelVisibility: String, Codable, CaseIterable, Sendable {
        /// Show only when the opened project uses this tool.
        case auto
        /// Always show the tool button and panel.
        case show
        /// Always hide the tool button and panel.
        case hide
    }

    /// Editor tabs that do not fit in one row.
    public enum TabOverflow: String, Codable, CaseIterable, Sendable {
        /// One row that scrolls sideways.
        case scroll
        /// More rows of tabs, so all of them stay visible (like Visual Studio).
        case wrap
    }

    public enum LineSpacing: String, Codable, CaseIterable, Sendable {
        case compact, normal, relaxed

        var factor: Double {
            switch self {
            case .compact: 1.45
            case .normal: 1.7
            case .relaxed: 2.0
            }
        }
    }

    /// Languages whose code intelligence can be turned off, by their LSP language id.
    public static let languageServerIDs = ["swift", "cpp", "python", "csharp", "java", "kotlin"]
    public static let fontSizes = 10...24
    public static let terminalFontSizes = 10...20
    public static let tabWidths = [2, 4, 8]
    public static let autoSaveDelays: [TimeInterval] = [0.5, 1, 2, 5]
    public static let defaultExcludedFolders = WorkspaceFileIndex.skippedFolders.sorted()

    /// Language of the interface, used from the next start.
    public var language = InterfaceLanguage.system
    public var proxy = ProxySettings()

    // Editor
    public var fontSize: Int
    public var tabWidth: Int
    /// Column of the right margin guide; nil hides it.
    public var rightMargin: Int?
    public var showIndentGuides: Bool
    /// Soft wrap long lines instead of scrolling sideways.
    public var wrapLines = false
    public var lineSpacing = LineSpacing.normal
    public var tabOverflow = TabOverflow.scroll
    public var showLineNumbers = true
    public var showUsageCounts = true
    /// Author and age of the last change to a declaration, next to its usage count.
    public var showCodeAuthor = true
    /// Show inferred type inlay hints from the language server.
    public var showTypeInlayHints = true
    /// Quick Documentation when the pointer rests on a name.
    public var showHoverDocumentation = true
    /// Show parameter name inlay hints from the language server.
    public var showParameterInlayHints = true
    /// Pin enclosing scope headers at the top of the editor while scrolling.
    public var stickyScroll = true
    public var showMinimap = true
    /// Show Git added/modified/deleted change bars in the gutter and overview ruler.
    public var showGitGutterMarkers = true
    /// Show inline Git blame (author, relative date, commit subject) after the current line.
    public var showInlineGitBlame = true
    public var rainbowBrackets = true
    public var highlightBracketPair = true
    public var highlightOccurrences = true
    public var highlightTasks = true
    public var syntaxColors = SyntaxColors()
    public var highlightCurrentLine = true
    /// Typing an opening bracket or quote inserts its closer.
    public var autoCloseBrackets = true
    /// Enter after `{`, `(`, `[` (and `:` in Python) indents the new line.
    public var smartIndent = true
    /// Home goes to the first non-blank character, then to the line start.
    public var smartHome = true
    /// Enable structural expand/shrink selection (Ctrl+W / Option+Up).
    public var structuralSelectionEnabled = true
    public var multiCursorEnabled = true
    /// Show a diff preview dialog before applying multi-file refactorings and renames.
    public var previewRefactorings = true
    /// Apply single-file refactorings in the active editor without opening the preview dialog.
    public var skipPreviewForSingleFileRefactoring = true
    /// Underline diagnostics in the editor; the Problems panel always lists them.
    public var showInlineProblems = true

    // Files
    public var autoSave: AutoSave
    public var autoSaveDelay: TimeInterval = 1
    public var trimTrailingWhitespace = false
    public var ensureFinalNewline = false
    /// Keep automatic local snapshots of edited, renamed, and deleted files outside the project.
    public var localHistoryEnabled = true
    /// Days to retain local history entries before pruning.
    public var localHistoryRetentionDays = 30
    /// Skip snapshotting files larger than this limit (in megabytes).
    public var localHistoryMaxFileMB = 5
    /// Open huge files in paged read-only mode (disables syntax highlighting and LSP).
    public var largeFileModeEnabled = true
    /// File size threshold in megabytes to switch into large-file mode.
    public var largeFileThresholdMB = 20
    /// Folder names skipped by the project index, Go to File and Find in Files.
    public var excludedFolders: [String] = EditorSettings.defaultExcludedFolders

    // Terminal
    /// Shell command line; empty uses the system default.
    public var terminalShell = ""
    public var terminalFontSize = 13

    // Run and debug
    public var saveBeforeRun = true
    public var clearRunConsole = true
    /// Android devices are shown in the right panel, and emulators started by the IDE have no window.
    public var showAndroidInIDE = true
    public var showDebugPanelOnStart = true
    /// Show paused variable values after the end of visible source lines while debugging.
    public var showInlineDebugValues = true
    /// Show clickable run/status icons in the editor gutter next to test functions and suites.
    public var showTestGutterIcons = true

    // Languages
    /// LSP language ids whose language server is not started.
    public var disabledLanguageServers: [String] = []

    // View — tool panel visibility
    public var nugetPanel: PanelVisibility = .auto
    public var gitPanels: PanelVisibility = .auto
    public var androidPanels: PanelVisibility = .auto
    public var showDebugPanelButton = true
    public var showTestsPanelButton = true
    public var showProblemsPanelButton = true
    public var showTerminalPanelButton = true
    public var showRunPanelButton = true
    public var showStructurePanelButton = true
    public var showMonitoringPanelButton = true
    public var showNotificationsPanelButton = true
    public var showAIPanelButton = true
    public var showDatabasePanelButton = true

    /// Ask once a day whether there is a newer version of the IDE.
    public var checksForUpdates = true

    // AI Assistant & Inline Completion
    public var ai = AISettings()

    public init(fontSize: Int = 13, tabWidth: Int = 4, rightMargin: Int? = 120,
                showIndentGuides: Bool = true, autoSave: AutoSave = .off) {
        self.fontSize = fontSize
        self.tabWidth = tabWidth
        self.rightMargin = rightMargin
        self.showIndentGuides = showIndentGuides
        self.autoSave = autoSave
        normalize()
    }

    /// Line height that keeps the chosen rhythm at any font size.
    public var lineHeight: Int { Int((Double(fontSize) * lineSpacing.factor).rounded()) }

    public mutating func normalize() {
        fontSize = min(max(fontSize, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        terminalFontSize = min(max(terminalFontSize, Self.terminalFontSizes.lowerBound), Self.terminalFontSizes.upperBound)
        if !Self.tabWidths.contains(tabWidth) { tabWidth = 4 }
        if let margin = rightMargin, !(40...400).contains(margin) { rightMargin = 120 }
        if !Self.autoSaveDelays.contains(autoSaveDelay) { autoSaveDelay = 1 }
        var seen: Set<String> = []
        excludedFolders = excludedFolders.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains("/") && !$0.contains("\\") && seen.insert($0).inserted }
        disabledLanguageServers = Array(Set(disabledLanguageServers).intersection(Self.languageServerIDs)).sorted()
        terminalShell = terminalShell.trimmingCharacters(in: .whitespacesAndNewlines)
        ai.normalize()
        proxy.normalize()
    }

    public func languageServerEnabled(_ languageID: String) -> Bool {
        // C and C++ share clangd.
        let id = languageID == "c" ? "cpp" : languageID
        return !disabledLanguageServers.contains(id)
    }

    public func isNuGetVisible(in ecosystem: ProjectEcosystem) -> Bool {
        switch nugetPanel {
        case .auto: ecosystem.usesNuGet
        case .show: true
        case .hide: false
        }
    }

    /// The Android panel and Logcat.
    public func isAndroidVisible(hasAndroidModule: Bool) -> Bool {
        switch androidPanels {
        case .auto: hasAndroidModule
        case .show: true
        case .hide: false
        }
    }

    public func isGitVisible(in ecosystem: ProjectEcosystem) -> Bool {
        switch gitPanels {
        case .auto: ecosystem.usesGit
        case .show: true
        case .hide: false
        }
    }

    // Missing keys fall back to defaults, so new settings never invalidate an old store.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        let d = EditorSettings()
        self.init(
            fontSize: value(.fontSize, d.fontSize),
            tabWidth: value(.tabWidth, d.tabWidth),
            rightMargin: c.contains(.rightMargin) ? ((try? c.decodeIfPresent(Int.self, forKey: .rightMargin)) ?? nil) : d.rightMargin,
            showIndentGuides: value(.showIndentGuides, d.showIndentGuides),
            autoSave: value(.autoSave, d.autoSave)
        )
        wrapLines = value(.wrapLines, d.wrapLines)
        lineSpacing = value(.lineSpacing, d.lineSpacing)
        language = value(.language, d.language)
        tabOverflow = value(.tabOverflow, d.tabOverflow)
        showLineNumbers = value(.showLineNumbers, d.showLineNumbers)
        showUsageCounts = value(.showUsageCounts, d.showUsageCounts)
        showCodeAuthor = value(.showCodeAuthor, d.showCodeAuthor)
        showTypeInlayHints = value(.showTypeInlayHints, d.showTypeInlayHints)
        showHoverDocumentation = value(.showHoverDocumentation, d.showHoverDocumentation)
        showParameterInlayHints = value(.showParameterInlayHints, d.showParameterInlayHints)
        stickyScroll = value(.stickyScroll, d.stickyScroll)
        showMinimap = value(.showMinimap, d.showMinimap)
        showGitGutterMarkers = value(.showGitGutterMarkers, d.showGitGutterMarkers)
        showInlineGitBlame = value(.showInlineGitBlame, d.showInlineGitBlame)
        rainbowBrackets = value(.rainbowBrackets, d.rainbowBrackets)
        highlightBracketPair = value(.highlightBracketPair, d.highlightBracketPair)
        highlightOccurrences = value(.highlightOccurrences, d.highlightOccurrences)
        highlightTasks = value(.highlightTasks, d.highlightTasks)
        syntaxColors = value(.syntaxColors, d.syntaxColors)
        highlightCurrentLine = value(.highlightCurrentLine, d.highlightCurrentLine)
        autoCloseBrackets = value(.autoCloseBrackets, d.autoCloseBrackets)
        smartIndent = value(.smartIndent, d.smartIndent)
        smartHome = value(.smartHome, d.smartHome)
        structuralSelectionEnabled = value(.structuralSelectionEnabled, d.structuralSelectionEnabled)
        multiCursorEnabled = value(.multiCursorEnabled, d.multiCursorEnabled)
        previewRefactorings = value(.previewRefactorings, d.previewRefactorings)
        skipPreviewForSingleFileRefactoring = value(.skipPreviewForSingleFileRefactoring, d.skipPreviewForSingleFileRefactoring)
        showInlineProblems = value(.showInlineProblems, d.showInlineProblems)
        autoSaveDelay = value(.autoSaveDelay, d.autoSaveDelay)
        trimTrailingWhitespace = value(.trimTrailingWhitespace, d.trimTrailingWhitespace)
        ensureFinalNewline = value(.ensureFinalNewline, d.ensureFinalNewline)
        localHistoryEnabled = value(.localHistoryEnabled, d.localHistoryEnabled)
        localHistoryRetentionDays = value(.localHistoryRetentionDays, d.localHistoryRetentionDays)
        localHistoryMaxFileMB = value(.localHistoryMaxFileMB, d.localHistoryMaxFileMB)
        largeFileModeEnabled = value(.largeFileModeEnabled, d.largeFileModeEnabled)
        largeFileThresholdMB = value(.largeFileThresholdMB, d.largeFileThresholdMB)
        excludedFolders = value(.excludedFolders, d.excludedFolders)
        terminalShell = value(.terminalShell, d.terminalShell)
        terminalFontSize = value(.terminalFontSize, d.terminalFontSize)
        saveBeforeRun = value(.saveBeforeRun, d.saveBeforeRun)
        clearRunConsole = value(.clearRunConsole, d.clearRunConsole)
        showAndroidInIDE = value(.showAndroidInIDE, d.showAndroidInIDE)
        showDebugPanelOnStart = value(.showDebugPanelOnStart, d.showDebugPanelOnStart)
        showInlineDebugValues = value(.showInlineDebugValues, d.showInlineDebugValues)
        showTestGutterIcons = value(.showTestGutterIcons, d.showTestGutterIcons)
        disabledLanguageServers = value(.disabledLanguageServers, d.disabledLanguageServers)
        nugetPanel = value(.nugetPanel, d.nugetPanel)
        gitPanels = value(.gitPanels, d.gitPanels)
        showDebugPanelButton = value(.showDebugPanelButton, d.showDebugPanelButton)
        showTestsPanelButton = value(.showTestsPanelButton, d.showTestsPanelButton)
        showProblemsPanelButton = value(.showProblemsPanelButton, d.showProblemsPanelButton)
        showTerminalPanelButton = value(.showTerminalPanelButton, d.showTerminalPanelButton)
        showRunPanelButton = value(.showRunPanelButton, d.showRunPanelButton)
        showStructurePanelButton = value(.showStructurePanelButton, d.showStructurePanelButton)
        showMonitoringPanelButton = value(.showMonitoringPanelButton, d.showMonitoringPanelButton)
        androidPanels = value(.androidPanels, d.androidPanels)
        showNotificationsPanelButton = value(.showNotificationsPanelButton, d.showNotificationsPanelButton)
        showAIPanelButton = value(.showAIPanelButton, d.showAIPanelButton)
        showDatabasePanelButton = value(.showDatabasePanelButton, d.showDatabasePanelButton)
        checksForUpdates = value(.checksForUpdates, d.checksForUpdates)
        ai = value(.ai, d.ai)
        proxy = value(.proxy, d.proxy)
        normalize()
    }

    private enum CodingKeys: String, CodingKey {
        case language, syntaxColors
        case rainbowBrackets, highlightBracketPair, highlightOccurrences, highlightTasks
        case fontSize, tabWidth, rightMargin, showIndentGuides, autoSave, wrapLines
        case lineSpacing, showLineNumbers, showUsageCounts, showCodeAuthor, showTypeInlayHints, showHoverDocumentation, showParameterInlayHints, stickyScroll, showMinimap, showGitGutterMarkers, showInlineGitBlame, highlightCurrentLine, showInlineProblems, tabOverflow
        case autoCloseBrackets, smartIndent, smartHome, structuralSelectionEnabled, multiCursorEnabled, previewRefactorings, skipPreviewForSingleFileRefactoring
        case autoSaveDelay, trimTrailingWhitespace, ensureFinalNewline, localHistoryEnabled, localHistoryRetentionDays, localHistoryMaxFileMB, largeFileModeEnabled, largeFileThresholdMB, excludedFolders
        case terminalShell, terminalFontSize, saveBeforeRun, clearRunConsole, showAndroidInIDE, showDebugPanelOnStart, showInlineDebugValues, showTestGutterIcons
        case disabledLanguageServers
        case nugetPanel, gitPanels, androidPanels
        case showDebugPanelButton, showTestsPanelButton, showProblemsPanelButton
        case showTerminalPanelButton, showRunPanelButton
        case showStructurePanelButton, showMonitoringPanelButton, showNotificationsPanelButton, showAIPanelButton, showDatabasePanelButton
        case checksForUpdates, ai, proxy
    }

    // A hidden right margin is stored as an explicit null: a missing key means "default".
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(tabWidth, forKey: .tabWidth)
        try c.encode(rightMargin, forKey: .rightMargin)
        try c.encode(showIndentGuides, forKey: .showIndentGuides)
        try c.encode(autoSave, forKey: .autoSave)
        try c.encode(wrapLines, forKey: .wrapLines)
        try c.encode(lineSpacing, forKey: .lineSpacing)
        try c.encode(language, forKey: .language)
        try c.encode(tabOverflow, forKey: .tabOverflow)
        try c.encode(showLineNumbers, forKey: .showLineNumbers)
        try c.encode(showUsageCounts, forKey: .showUsageCounts)
        try c.encode(showCodeAuthor, forKey: .showCodeAuthor)
        try c.encode(showTypeInlayHints, forKey: .showTypeInlayHints)
        try c.encode(showHoverDocumentation, forKey: .showHoverDocumentation)
        try c.encode(showParameterInlayHints, forKey: .showParameterInlayHints)
        try c.encode(stickyScroll, forKey: .stickyScroll)
        try c.encode(showMinimap, forKey: .showMinimap)
        try c.encode(showGitGutterMarkers, forKey: .showGitGutterMarkers)
        try c.encode(showInlineGitBlame, forKey: .showInlineGitBlame)
        try c.encode(rainbowBrackets, forKey: .rainbowBrackets)
        try c.encode(highlightBracketPair, forKey: .highlightBracketPair)
        try c.encode(highlightOccurrences, forKey: .highlightOccurrences)
        try c.encode(highlightTasks, forKey: .highlightTasks)
        try c.encode(syntaxColors, forKey: .syntaxColors)
        try c.encode(highlightCurrentLine, forKey: .highlightCurrentLine)
        try c.encode(autoCloseBrackets, forKey: .autoCloseBrackets)
        try c.encode(smartIndent, forKey: .smartIndent)
        try c.encode(smartHome, forKey: .smartHome)
        try c.encode(structuralSelectionEnabled, forKey: .structuralSelectionEnabled)
        try c.encode(multiCursorEnabled, forKey: .multiCursorEnabled)
        try c.encode(previewRefactorings, forKey: .previewRefactorings)
        try c.encode(skipPreviewForSingleFileRefactoring, forKey: .skipPreviewForSingleFileRefactoring)
        try c.encode(showInlineProblems, forKey: .showInlineProblems)
        try c.encode(autoSaveDelay, forKey: .autoSaveDelay)
        try c.encode(trimTrailingWhitespace, forKey: .trimTrailingWhitespace)
        try c.encode(ensureFinalNewline, forKey: .ensureFinalNewline)
        try c.encode(localHistoryEnabled, forKey: .localHistoryEnabled)
        try c.encode(localHistoryRetentionDays, forKey: .localHistoryRetentionDays)
        try c.encode(localHistoryMaxFileMB, forKey: .localHistoryMaxFileMB)
        try c.encode(largeFileModeEnabled, forKey: .largeFileModeEnabled)
        try c.encode(largeFileThresholdMB, forKey: .largeFileThresholdMB)
        try c.encode(excludedFolders, forKey: .excludedFolders)
        try c.encode(terminalShell, forKey: .terminalShell)
        try c.encode(terminalFontSize, forKey: .terminalFontSize)
        try c.encode(saveBeforeRun, forKey: .saveBeforeRun)
        try c.encode(clearRunConsole, forKey: .clearRunConsole)
        try c.encode(showAndroidInIDE, forKey: .showAndroidInIDE)
        try c.encode(showDebugPanelOnStart, forKey: .showDebugPanelOnStart)
        try c.encode(showInlineDebugValues, forKey: .showInlineDebugValues)
        try c.encode(showTestGutterIcons, forKey: .showTestGutterIcons)
        try c.encode(disabledLanguageServers, forKey: .disabledLanguageServers)
        try c.encode(nugetPanel, forKey: .nugetPanel)
        try c.encode(gitPanels, forKey: .gitPanels)
        try c.encode(showDebugPanelButton, forKey: .showDebugPanelButton)
        try c.encode(showTestsPanelButton, forKey: .showTestsPanelButton)
        try c.encode(showProblemsPanelButton, forKey: .showProblemsPanelButton)
        try c.encode(showTerminalPanelButton, forKey: .showTerminalPanelButton)
        try c.encode(showRunPanelButton, forKey: .showRunPanelButton)
        try c.encode(showStructurePanelButton, forKey: .showStructurePanelButton)
        try c.encode(showMonitoringPanelButton, forKey: .showMonitoringPanelButton)
        try c.encode(androidPanels, forKey: .androidPanels)
        try c.encode(showNotificationsPanelButton, forKey: .showNotificationsPanelButton)
        try c.encode(checksForUpdates, forKey: .checksForUpdates)
        try c.encode(showAIPanelButton, forKey: .showAIPanelButton)
        try c.encode(showDatabasePanelButton, forKey: .showDatabasePanelButton)
        try c.encode(ai, forKey: .ai)
        try c.encode(proxy, forKey: .proxy)
    }

    public static func load(from data: Data?) -> EditorSettings {
        guard let data, let settings = try? JSONDecoder().decode(EditorSettings.self, from: data) else {
            return EditorSettings()
        }
        return settings
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }

    /// Applies the save-time clean-ups to `text`, keeping its line endings.
    public func preparedForSave(_ text: String) -> String {
        guard trimTrailingWhitespace || ensureFinalNewline else { return text }
        var result = text
        if trimTrailingWhitespace {
            // Work on scalars: "\r\n" is a single Character, so Character-based splitting misses it.
            // `components(separatedBy: "\n")` does not split "\r\n" with Foundation on Windows.
            result = result.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
                var scalars = line
                let carriageReturn = scalars.last == "\r"
                if carriageReturn { scalars = scalars.dropLast() }
                while let last = scalars.last, last == " " || last == "\t" { scalars = scalars.dropLast() }
                return String(String.UnicodeScalarView(scalars)) + (carriageReturn ? "\r" : "")
            }.joined(separator: "\n")
        }
        if ensureFinalNewline && !result.isEmpty && result.unicodeScalars.last != "\n" {
            result += result.contains("\r\n") ? "\r\n" : "\n"
        }
        return result
    }
}
