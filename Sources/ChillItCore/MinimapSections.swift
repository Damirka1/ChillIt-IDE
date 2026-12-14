import Foundation

/// A semantic landmark shown on the editor minimap (type, function, or MARK/region comment).
public struct MinimapSection: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case type
        case function
        case mark
    }

    public let line: Int
    public let title: String
    public let kind: Kind

    public init(line: Int, title: String, kind: Kind) {
        self.line = line
        self.title = title
        self.kind = kind
    }
}

/// Extracts semantic minimap landmarks from LSP `documentSymbol` results and source comments
/// (`// MARK:`, `#region`, `#pragma mark`), with a syntax fallback when no LSP symbols are available.
public enum MinimapSections {
    /// Builds sorted, deduplicated minimap sections combining MARK/region comments with LSP symbols
    /// (or syntax declarations if `lspSymbols` is empty).
    public static func extract(
        lines: [String],
        language: SourceLanguage,
        lspSymbols: [LSPSymbol] = []
    ) -> [MinimapSection] {
        var byLine: [Int: MinimapSection] = [:]

        // 1. Always scan for explicit MARK / region headers in comments.
        for (idx, line) in lines.enumerated() {
            if let markTitle = parseMarkOrRegion(line) {
                byLine[idx] = MinimapSection(line: idx, title: markTitle, kind: .mark)
            }
        }

        // 2. Prefer LSP document symbols for types and top-level / member functions.
        if !lspSymbols.isEmpty {
            for sym in lspSymbols where sym.depth <= 1 && lines.indices.contains(sym.line) {
                guard byLine[sym.line] == nil else { continue }
                if let kind = sectionKind(forLSPKind: sym.kind) {
                    byLine[sym.line] = MinimapSection(line: sym.line, title: sym.name, kind: kind)
                }
            }
        } else {
            // 3. Syntax fallback when LSP is not attached.
            for (idx, line) in lines.enumerated() {
                guard byLine[idx] == nil else { continue }
                if let decl = parseSyntaxDeclaration(line, language: language) {
                    byLine[idx] = MinimapSection(line: idx, title: decl.title, kind: decl.kind)
                }
            }
        }

        return byLine.values.sorted { $0.line < $1.line }
    }

    private static func sectionKind(forLSPKind kind: Int) -> MinimapSection.Kind? {
        switch kind {
        case 2, 3, 5, 10, 11, 23: // module, namespace, class, enum, interface, struct
            return .type
        case 6, 9, 12: // method, constructor, function
            return .function
        default:
            return nil
        }
    }

    /// Parses `// MARK: - Title`, `# MARK: Title`, `#region Title`, `#pragma mark - Title`.
    static func parseMarkOrRegion(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let prefixes = ["// MARK:", "//MARK:", "# MARK:", "#region ", "#pragma mark "]
        for prefix in prefixes {
            if trimmed.hasPrefix(prefix) {
                var rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("-") {
                    rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                if !rest.isEmpty { return rest }
            }
        }
        return nil
    }

    private static func parseSyntaxDeclaration(
        _ line: String,
        language: SourceLanguage
    ) -> (title: String, kind: MinimapSection.Kind)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("//"),
              !trimmed.hasPrefix("#"),
              !trimmed.hasPrefix("/*"),
              !trimmed.hasPrefix("*") else { return nil }

        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == ":" || $0 == "<" || $0 == "{" })
            .map(String.init)
        guard tokens.count >= 2 else { return nil }

        let typeKeywords: Set<String> = ["class", "struct", "enum", "protocol", "interface", "extension", "record", "trait", "impl"]
        let funcKeywords: Set<String> = ["func", "def", "fn", "function"]

        for (i, tok) in tokens.enumerated() where i + 1 < tokens.count {
            if typeKeywords.contains(tok) {
                let name = tokens[i + 1]
                if isIdentifier(name) { return (name, .type) }
            } else if funcKeywords.contains(tok) {
                let name = tokens[i + 1]
                if isIdentifier(name) { return (name, .function) }
            }
        }
        return nil
    }

    private static func isIdentifier(_ s: String) -> Bool {
        guard let first = s.first, first.isLetter || first == "_" else { return false }
        return s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }
}
