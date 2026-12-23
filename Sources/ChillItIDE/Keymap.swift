import AlloyApp
import ChillItCore
import Foundation

/// The shortcut scheme the user starts from; their own changes go on top.
enum KeymapPreset: String, CaseIterable {
    case jetBrains, vsCode

    var title: String {
        switch self {
        case .jetBrains: "JetBrains"
        case .vsCode: "VS Code"
        }
    }

    /// Shortcuts that differ from the JetBrains-style defaults, by command id; nil removes a shortcut
    /// that would collide with one the scheme uses for something else.
    var changes: [String: KeyChord?] {
        switch self {
        case .jetBrains: [:]
        case .vsCode: Self.vsCodeChanges
        }
    }

    private static let vsCodeChanges: [String: KeyChord?] = {
        let primary: KeyModifiers = .primary
        var map: [String: KeyChord?] = [
            // Navigation and search.
            "goToFile": KeyChord(.character("p"), modifiers: primary),
            "open": nil,
            "findAction": KeyChord(.character("p"), modifiers: [.primary, .shift]),
            "goToClass": KeyChord(.character("t"), modifiers: primary),
            "goToSymbolJetBrains": nil,
            "fileStructure": KeyChord(.character("o"), modifiers: [.primary, .shift]),
            "goToSymbol": nil,
            "definition": nil,
            "implementation": KeyChord(.f12, modifiers: primary),
            "typeDeclaration": nil,
            "nextMethod": nil,
            "previousMethod": nil,
            "rename": KeyChord(.f2),
            "goToLine": nil,
            "parameterInfo": KeyChord(.character(" "), modifiers: [.primary, .shift]),
            "settings": KeyChord(.character(","), modifiers: primary),
            "nextProblem": KeyChord(.f8),
            "previousProblem": KeyChord(.f8, modifiers: .shift),
            "reformat": KeyChord(.character("f"), modifiers: [.alt, .shift]),
            "updateProject": nil,
            "recentLocations": nil,
            // Editing.
            "duplicateLine": KeyChord(.down, modifiers: [.alt, .shift]),
            "moveLineUp": KeyChord(.up, modifiers: .alt),
            "moveLineDown": KeyChord(.down, modifiers: .alt),
            "addNextOccurrence": KeyChord(.character("d"), modifiers: primary),
            "unselectOccurrence": nil,
            "blockComment": KeyChord(.character("a"), modifiers: [.alt, .shift]),
            "matchingBracket": KeyChord(.character("\\"), modifiers: [.primary, .shift]),
            "newLineBelow": KeyChord(.return, modifiers: primary),
            "newLineAbove": KeyChord(.return, modifiers: [.primary, .shift]),
            "joinLines": nil,
            "toggleCase": nil,
            "pasteFromHistory": nil,
            "expandSelection": KeyChord(.right, modifiers: [.alt, .shift]),
            "shrinkSelection": KeyChord(.left, modifiers: [.alt, .shift]),
            // Tabs and panels.
            "sidebar": KeyChord(.character("b"), modifiers: primary),
            "commitTool": nil,
            "terminal": KeyChord(.character("`"), modifiers: .control),
            "nextTab": KeyChord(.pageDown, modifiers: .control),
            "previousTab": KeyChord(.pageUp, modifiers: .control),
            "back": KeyChord(.left, modifiers: .alt),
            "forward": KeyChord(.right, modifiers: .alt),
            "hideAllPanels": KeyChord(.character("j"), modifiers: primary),
            "newTerminal": KeyChord(.character("`"), modifiers: [.control, .shift]),
            // Run and debug.
            "run": KeyChord(.f5, modifiers: .control),
            "debug": KeyChord(.f5),
            "resume": nil,
            "stop": KeyChord(.f5, modifiers: .shift),
            "build": KeyChord(.character("b"), modifiers: [.primary, .shift]),
            "stepOver": KeyChord(.f10),
            "stepInto": KeyChord(.f11),
            "stepOut": KeyChord(.f11, modifiers: .shift),
            "toggleBreakpoint": KeyChord(.f9),
            "toggleBookmark": KeyChord(.character("k"), modifiers: [.primary, .alt]),
            "runToCursor": nil,
            "evaluate": nil,
            "commit": nil,
            "push": nil,
            "rollbackFile": nil,
        ]
        #if !os(macOS)
        // Ctrl+W closes a tab in VS Code on Windows and Linux.
        map["closeTab"] = KeyChord(.character("w"), modifiers: .control)
        #endif
        return map
    }()
}

/// The user's keymap: the chosen preset and their own shortcuts, saved in the preferences.
struct KeymapSettings {
    static let presetKey = "keymap.preset"
    static let overridesKey = "keymap.overrides"

    var preset: KeymapPreset
    /// Command id → shortcut name ("" removes the shortcut).
    var overrides: [String: String]

    static func load() -> KeymapSettings {
        let preset = UserDefaults.standard.string(forKey: presetKey).flatMap(KeymapPreset.init(rawValue:)) ?? .jetBrains
        let overrides = UserDefaults.standard.dictionary(forKey: overridesKey) as? [String: String] ?? [:]
        return KeymapSettings(preset: preset, overrides: overrides)
    }

    func save() {
        Preferences.set(preset.rawValue, forKey: Self.presetKey)
        Preferences.set(overrides, forKey: Self.overridesKey)
    }

    /// The shortcut a command gets: the user's own, else the preset's, else its default.
    func shortcut(for id: String, default chord: KeyChord?) -> KeyChord? {
        if let name = overrides[id] { return name.isEmpty ? nil : KeyChord(storageName: name) }
        if let changed = preset.changes[id] { return changed }
        return chord
    }
}

/// Shows a command's shortcut; pressed, it waits for the next key combination and reports it.
/// Escape cancels, Backspace alone removes the shortcut.
final class KeyCaptureButton: Widget, KeyInputReceiver {
    var onCapture: (KeyChord?) -> Void = { _ in }
    private let label: Label
    private let background = RectangleWidget()
    private let keys: String
    private let isConflict: Bool
    private var isCapturing = false

    init(renderer: TextRenderer, keys: String, isConflict: Bool) {
        self.keys = keys
        self.isConflict = isConflict
        label = Label(renderer, keys.isEmpty ? L("None") : keys, size: 12, role: isConflict ? .danger : .secondary)
        super.init()
        background.cornerRadius = 6
        background.isHitTestVisible = false
        label.isHitTestVisible = false
        addChild(background)
        addChild(label)
        cursor = .pointingHand
        accessibilityLabel = L("Change shortcut")
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let text = label.layoutSize(CGSize(width: 400, height: 26))
        return CGSize(width: max(120, ceil(text.width) + 20), height: 26)
    }

    override func touchBegan(at localPoint: CGPoint) -> Bool { true }
    override func touchEnded(at localPoint: CGPoint) -> Bool {
        guard bounds.contains(localPoint) else { return true }
        isCapturing = true
        label.string = L("Press keys…")
        label.role = .accent
        resolvedInputHandler?.becomeFirstResponder(self)
        setNeedsLayout()
        return true
    }

    var isMultiline: Bool { false }
    var consumesTabKey: Bool { true }
    var consumesEscapeKey: Bool { true }

    func didBecomeFirstResponder() {}
    func didResignFirstResponder() {
        guard isCapturing else { return }
        isCapturing = false
        label.string = keys.isEmpty ? L("None") : keys
        label.role = isConflict ? .danger : .secondary
        setNeedsLayout()
    }

    func handleKey(_ event: KeyEvent) -> Bool {
        guard isCapturing, event.phase == .down else { return isCapturing }
        if [.shift, .control, .option, .command].contains(event.key) { return true }
        if event.modifiers.isEmpty, event.key == .escape {
            resolvedInputHandler?.resignFirstResponder()
            return true
        }
        let chord: KeyChord?
        if event.modifiers.isEmpty, event.key == .backspace {
            chord = nil
        } else {
            var key = event.physicalKey
            if case .character(let c) = key, let lower = String(c).lowercased().first { key = .character(lower) }
            chord = KeyChord(key, modifiers: event.modifiers)
        }
        isCapturing = false
        resolvedInputHandler?.resignFirstResponder()
        onCapture(chord)
        return true
    }

    func insertCharacter(_ char: Character) {}
    func deleteBackward() {}
    func deleteForward() {}
    func moveCursor(by delta: Int) {}
    func moveCursorUp() {}
    func moveCursorDown() {}
    func submit() {}

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        background.frame = bounds
        background.color = isCapturing ? palette.selectionActive : palette.hover
        let text = label.layoutSize(CGSize(width: bounds.width - 16, height: bounds.height))
        label.frame = CGRect(x: 10, y: ((bounds.height - text.height) / 2).rounded(), width: min(bounds.width - 16, ceil(text.width) + 1), height: text.height)
        label.layout()
    }
}

/// A command's shortcut in Settings: the button that records new keys, and Reset when changed.
final class KeymapRowControl: Widget {
    private let capture: KeyCaptureButton
    private let reset: TextButton?

    init(renderer: TextRenderer, shortcut: SettingsOverlay.Shortcut,
         onChange: @escaping (KeyChord?) -> Void, onReset: @escaping () -> Void) {
        capture = KeyCaptureButton(renderer: renderer, keys: shortcut.keys, isConflict: shortcut.conflict != nil)
        reset = shortcut.isCustom ? TextButton(renderer, L("Reset")) { onReset() } : nil
        super.init()
        capture.onCapture = onChange
        addChild(capture)
        if let reset { addChild(reset) }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let width = capture.sizeThatFits(proposed).width + (reset.map { $0.sizeThatFits(proposed).width + 8 } ?? 0)
        return CGSize(width: width, height: 26)
    }

    override func layoutSubviews() {
        var x: CGFloat = 0
        if let reset {
            let width = reset.sizeThatFits(bounds.size).width
            reset.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            reset.layout()
            x = width + 8
        }
        capture.frame = CGRect(x: x, y: 0, width: bounds.width - x, height: bounds.height)
        capture.layout()
    }
}
