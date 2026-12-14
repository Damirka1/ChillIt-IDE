import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// Feeds semantic sections (LSP `documentSymbol` + `MARK:`/`#region` + syntax fallback)
/// into the active `CodeEditorWidget`'s minimap without blocking the main thread.
///
/// Sections are extracted on a background queue once typing pauses, and the language
/// server is asked for symbols at the same moment, not on every keystroke.
@MainActor
final class MinimapController {
    private final class Job: Sendable {
        let cancelled = Atomic(false)
        let result = Mutex<[MinimapSection]?>(nil)
    }

    private static let debounce: TimeInterval = 0.3
    private let queue = DispatchQueue(label: "ChillItIDE.minimap", qos: .utility)
    private weak var lastEditor: CodeEditorWidget?
    private var lastDocumentID: String?
    private var lastLanguage: SourceLanguage = .plainText
    private var lastRevision: UInt64 = 0
    private var symbolRequestID: Int?
    private var cachedSymbols: [LSPSymbol] = []
    private var job: Job?
    /// Symbols are refreshed when the extraction after the latest edit runs.
    private var wantsSymbols = false
    private var wake: (@Sendable () -> Void)?

    func reset() {
        job?.cancelled.store(true, ordering: .relaxed)
        job = nil
        lastEditor?.minimapSections = []
        lastEditor = nil
        lastDocumentID = nil
        lastRevision = 0
        symbolRequestID = nil
        cachedSymbols = []
    }

    func receive(_ requestID: Int, symbols: [LSPSymbol]) -> Bool {
        guard symbolRequestID == requestID else { return false }
        symbolRequestID = nil
        cachedSymbols = symbols
        if let editor = lastEditor { schedule(editor: editor, delay: 0, wake: wake) }
        return true
    }

    func update(
        editor: CodeEditorWidget?,
        documentID: String?,
        language: SourceLanguage,
        services: LanguageServices,
        enabled: Bool,
        wake: @escaping @Sendable () -> Void
    ) {
        self.wake = wake
        guard let editor, let documentID, enabled else {
            if let editor, !editor.minimapSections.isEmpty { editor.minimapSections = [] }
            return
        }

        if editor !== lastEditor || documentID != lastDocumentID || editor.textRevision != lastRevision {
            let switchedDoc = editor !== lastEditor || documentID != lastDocumentID
            lastEditor = editor
            lastDocumentID = documentID
            lastLanguage = language
            lastRevision = editor.textRevision
            if switchedDoc {
                cachedSymbols = []
                symbolRequestID = nil
            }
            wantsSymbols = true
            schedule(editor: editor, delay: switchedDoc ? 0 : Self.debounce, wake: wake)
        }

        if let sections = job?.result.withLock({ $0 }) {
            job = nil
            editor.minimapSections = sections.map { s in
                let kind: EditorMinimapSection.Kind = switch s.kind {
                case .type: .type
                case .function: .function
                case .mark: .mark
                }
                return EditorMinimapSection(line: s.line, title: s.title, kind: kind)
            }
            // Typing has paused long enough for the extraction to run: ask the server once.
            if wantsSymbols, symbolRequestID == nil {
                wantsSymbols = false
                symbolRequestID = services.symbols(id: documentID)
            }
        }
    }

    private func schedule(editor: CodeEditorWidget, delay: TimeInterval, wake: (@Sendable () -> Void)?) {
        job?.cancelled.store(true, ordering: .relaxed)
        let task = Job()
        job = task
        let lines = editor.lines
        let language = lastLanguage
        let symbols = cachedSymbols
        queue.asyncAfter(deadline: .now() + delay) {
            guard !task.cancelled.load(ordering: .relaxed) else { return }
            let sections = MinimapSections.extract(lines: lines, language: language, lspSymbols: symbols)
            guard !task.cancelled.load(ordering: .relaxed) else { return }
            task.result.withLock { $0 = sections }
            wake?()
        }
    }
}
