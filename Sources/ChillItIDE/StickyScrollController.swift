import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// Computes enclosing sticky-scroll scopes off the main thread (merging LSP symbols
/// when available with a syntax-based fallback) and updates `editor.stickyLines`.
@MainActor
final class StickyScrollController {
    private final class Job: Sendable {
        let cancelled = Atomic(false)
        let result = Mutex<[StickyScope]?>(nil)
    }

    private let queue = DispatchQueue(label: "ChillItIDE.stickyScroll", qos: .userInitiated)
    private var job: Job?
    private weak var activeEditor: CodeEditorWidget?
    private var activeDocID: String?
    private var revision: UInt64 = 0
    private var syntaxScopes: [StickyScope] = []
    private var symbolScopes: [StickyScope] = []
    private var mergedScopes: [StickyScope] = []
    private var symbolRequestID: Int?
    private var wantsSymbols = false
    private var lastTopLine: Int = -1

    func reset() {
        job?.cancelled.store(true, ordering: .relaxed)
        job = nil
        activeEditor?.stickyLines = []
        activeEditor = nil
        activeDocID = nil
        revision = 0
        syntaxScopes = []
        symbolScopes = []
        mergedScopes = []
        symbolRequestID = nil
        lastTopLine = -1
    }

    func receive(_ requestID: Int, symbols: [LSPSymbol]) -> Bool {
        guard symbolRequestID == requestID else { return false }
        symbolRequestID = nil
        symbolScopes = StickyScopes.fromSymbols(symbols)
        mergedScopes = StickyScopes.merge(symbols: symbolScopes, syntax: syntaxScopes)
        lastTopLine = -1
        return true
    }

    func update(
        id: String?,
        editor: CodeEditorWidget?,
        language: SourceLanguage,
        services: LanguageServices,
        enabled: Bool,
        wake: @escaping @Sendable () -> Void
    ) {
        guard enabled, let id, let editor else {
            if activeEditor != nil { reset() }
            return
        }

        if activeEditor !== editor || activeDocID != id || revision != editor.textRevision {
            let sameDoc = activeEditor === editor && activeDocID == id
            job?.cancelled.store(true, ordering: .relaxed)
            job = nil
            if !sameDoc {
                activeEditor?.stickyLines = []
                symbolScopes = []
                symbolRequestID = nil
            }
            activeEditor = editor
            activeDocID = id
            revision = editor.textRevision
            syntaxScopes = []
            mergedScopes = symbolScopes
            lastTopLine = -1

            let task = Job()
            job = task
            let lines = editor.lines
            queue.asyncAfter(deadline: .now() + (sameDoc ? 0.15 : 0)) {
                guard !task.cancelled.load(ordering: .relaxed) else { return }
                let scopes = StickyScopes.fromSyntax(lines: lines, language: language) {
                    task.cancelled.load(ordering: .relaxed)
                }
                guard !task.cancelled.load(ordering: .relaxed) else { return }
                task.result.withLock { $0 = scopes }
                wake()
            }

            wantsSymbols = true
        }

        if let ready = job?.result.withLock({ $0 }) {
            syntaxScopes = ready
            job = nil
            // The debounced syntax pass ran, so typing paused: refresh symbols once, not per keystroke.
            if wantsSymbols, symbolRequestID == nil {
                wantsSymbols = false
                symbolRequestID = services.symbols(id: id)
            }
            mergedScopes = StickyScopes.merge(symbols: symbolScopes, syntax: syntaxScopes)
            lastTopLine = -1
        }

        let topLine = max(0, Int(floor(editor.topVisibleSourceLine)))
        guard topLine != lastTopLine else { return }
        lastTopLine = topLine
        editor.stickyLines = StickyScopes.activeLines(
            forTopLine: topLine,
            scopes: mergedScopes,
            maxLines: StickyScopes.defaultMaxLines
        )
    }
}
