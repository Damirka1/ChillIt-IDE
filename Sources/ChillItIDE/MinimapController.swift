import AlloyApp
import ChillItCore
import Foundation

/// Feeds semantic sections (LSP `documentSymbol` + `MARK:`/`#region` + syntax fallback)
/// into the active `CodeEditorWidget`'s minimap without blocking the main thread.
@MainActor
final class MinimapController {
    private weak var lastEditor: CodeEditorWidget?
    private var lastDocumentID: String?
    private var lastLanguage: SourceLanguage = .plainText
    private var lastRevision: UInt64 = 0
    private var symbolRequestID: Int?
    private var cachedSymbols: [LSPSymbol] = []

    func reset() {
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
        if let editor = lastEditor {
            apply(lines: editor.lines, language: lastLanguage, symbols: symbols, to: editor)
        }
        return true
    }

    func update(
        editor: CodeEditorWidget?,
        documentID: String?,
        language: SourceLanguage,
        services: LanguageServices,
        enabled: Bool
    ) {
        guard let editor, let documentID, enabled else {
            editor?.minimapSections = []
            return
        }

        if editor !== lastEditor || documentID != lastDocumentID || editor.textRevision != lastRevision {
            let switchedDoc = documentID != lastDocumentID
            lastEditor = editor
            lastDocumentID = documentID
            lastLanguage = language
            lastRevision = editor.textRevision
            if switchedDoc {
                cachedSymbols = []
                symbolRequestID = nil
            }

            // Apply immediately with cached LSP symbols or syntax fallback.
            apply(lines: editor.lines, language: language, symbols: cachedSymbols, to: editor)

            // Refresh LSP document symbols asynchronously when a server is attached.
            if symbolRequestID == nil {
                symbolRequestID = services.symbols(id: documentID)
            }
        }
    }

    private func apply(lines: [String], language: SourceLanguage, symbols: [LSPSymbol], to editor: CodeEditorWidget) {
        let sections = MinimapSections.extract(lines: lines, language: language, lspSymbols: symbols)
        editor.minimapSections = sections.map { s in
            let kind: EditorMinimapSection.Kind = switch s.kind {
            case .type: .type
            case .function: .function
            case .mark: .mark
            }
            return EditorMinimapSection(line: s.line, title: s.title, kind: kind)
        }
    }
}
