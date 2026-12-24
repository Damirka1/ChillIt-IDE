#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

/// A project folder opened in the window and used like a person does: by clicks and keys.
@MainActor final class WindowProject {
    static let size = CGSize(width: 1500, height: 900)
    let harness: WindowHarness
    let folder: URL
    var window: WorkspaceWindow { harness.window }
    var root: Widget { harness.window.root }

    /// nil without a Metal device. `prepare` fills the folder before it is opened.
    init?(size: CGSize = WindowProject.size, appearance: Appearance = .dark, _ prepare: (URL) throws -> Void) throws {
        guard let harness = try WindowHarness(size: size, appearance: appearance) else { return nil }
        self.harness = harness
        // macOS spells this folder in two ways, `/var` and `/private/var`; the window must not care.
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ChillItIDETests-" + UUID().uuidString)
        // The history of saved files is the user's own.
        harness.window.settings.localHistoryEnabled = false
        harness.window.settings.autoSave = .off
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try prepare(folder)
        } catch {
            close()
            throw error
        }
        harness.window.open(path: folder.path)
        let isOpen = harness.run(until: { harness.window.openFolder != nil && !harness.window.isOpening && !harness.window.isIndexing })
        #expect(isOpen, "The folder did not open")
    }

    func close() {
        window.shutdown()
        try? FileManager.default.removeItem(at: folder)
    }

    func write(_ name: String, _ text: String) throws {
        try FileIOGate.write(Data(text.utf8), to: folder.appendingPathComponent(name))
    }

    func read(_ name: String) -> String? {
        (try? FileIOGate.read(folder.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) }
    }

    func all<T: Widget>(_ type: T.Type, in widget: Widget? = nil) -> [T] {
        let widget = widget ?? root
        return ((widget as? T).map { [$0] } ?? []) + widget.children.flatMap { all(type, in: $0) }
    }

    func run(until done: () -> Bool, limit: Double = 10) -> Bool { harness.run(until: done, limit: limit) }

    func steps(_ count: Int = 20) { for _ in 0..<count { harness.step() } }

    // `#expect` prints the objects named in its condition, and printing a widget never ends:
    // these take plain values.
    func expect(_ condition: Bool, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(condition, comment, sourceLocation: sourceLocation)
    }

    func expect<T: Equatable>(_ value: T, _ expected: T, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(value == expected, sourceLocation: sourceLocation)
    }

    // MARK: - Files

    /// The editor of the file that is shown.
    func editor() throws -> CodeEditorWidget {
        try #require(all(CodeEditorWidget.self).first { !$0.absoluteFrame.isEmpty })
    }

    @discardableResult func show(_ name: String) throws -> CodeEditorWidget {
        window.open(path: folder.appendingPathComponent(name).path)
        let isShown = run(until: { window.displayedDocumentURL?.lastPathComponent == (name as NSString).lastPathComponent })
        #expect(isShown, "\(name) did not open")
        steps()
        return try editor()
    }

    /// Types at the start of the shown file, which leaves it with an unsaved edit.
    func type(_ text: String) throws {
        let editor = try editor()
        editor.moveCursorTo(0, extendSelection: false)
        harness.context.inputHandler.becomeFirstResponder(editor)
        editor.insertString(text)
        steps(3)
    }

    var openTabs: [String] { all(EditorTabBar.self).flatMap(\.tabs).filter { !$0.id.isEmpty }.map { ($0.id as NSString).lastPathComponent } }

    // MARK: - Mouse and keys

    private static func isShown(_ widget: Widget) -> Bool {
        var next: Widget? = widget
        while let current = next {
            if current.frame.isEmpty { return false }
            next = current.parent
        }
        return true
    }

    /// The visible controls with this text; a link in a notification has it only in its label.
    func controls(_ text: String, in widget: Widget? = nil) -> [Widget] {
        all(Widget.self, in: widget).filter { control in
            guard !(control is TextWidget), Self.isShown(control) else { return false }
            return control.accessibilityLabel == text
                || control is BalloonLinkButton && control.children.contains { ($0 as? TextWidget)?.string == text }
        }
    }

    func isShown(_ text: String, in widget: Widget? = nil) -> Bool { !controls(text, in: widget).isEmpty }

    func texts(in widget: Widget? = nil) -> [String] { all(TextWidget.self, in: widget).filter(Self.isShown).map(\.string) }

    func click(at point: CGPoint, button: PointerEvent.Button = .primary) {
        let input = harness.context.inputHandler
        input.handlePointerDown(PointerEvent(position: point, button: button, clickCount: 1), viewportSize: Self.size)
        input.handlePointerUp(PointerEvent(position: point, button: button, clickCount: 1))
        steps(3)
    }

    /// Presses the button in its middle: whatever covers it gets the click instead.
    func click(_ text: String, in widget: Widget? = nil, button: PointerEvent.Button = .primary,
               sourceLocation: SourceLocation = #_sourceLocation) throws {
        let isThere = run(until: { isShown(text, in: widget) }, limit: 5)
        #expect(isThere, "No “\(text)” to click", sourceLocation: sourceLocation)
        let frame = try #require(controls(text, in: widget).first, sourceLocation: sourceLocation).absoluteFrame
        click(at: CGPoint(x: frame.midX, y: frame.midY), button: button)
    }

    func press(_ key: Key, _ modifiers: KeyModifiers = [], characters: String = "") {
        let input = harness.context.inputHandler
        _ = input.handleKey(KeyEvent(key: key, modifiers: modifiers, characters: characters))
        _ = input.handleKey(KeyEvent(key: key, modifiers: modifiers, phase: .up))
        steps(3)
    }
}
#endif
