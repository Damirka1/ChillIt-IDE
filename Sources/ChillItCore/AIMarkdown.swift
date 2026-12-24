import Foundation

/// The small part of Markdown chat answers use outside code blocks: headings, bullet and
/// numbered lists, `**strong**` and `` `code` `` runs. Fenced code is split off before this.
public enum AIMarkdown {
    public enum Run: Equatable, Sendable {
        case plain(String)
        case strong(String)
        case code(String)
    }

    public enum Block: Equatable, Sendable {
        case heading([Run])
        case paragraph([Run])
        /// `marker` is "•" for bullets or "3." for numbered items; `level` counts indentation.
        case listItem(marker: String, level: Int, [Run])
        case gap
    }

    public static func blocks(_ text: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        func flush() {
            guard !paragraph.isEmpty else { return }
            result.append(.paragraph(runs(paragraph.joined(separator: "\n"))))
            paragraph.removeAll()
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flush()
                if let last = result.last, last != .gap { result.append(.gap) }
                continue
            }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.count
            if trimmed.hasPrefix("#"), let space = trimmed.firstIndex(of: " "),
               trimmed[..<space].allSatisfy({ $0 == "#" }) {
                flush()
                result.append(.heading(runs(String(trimmed[trimmed.index(after: space)...]))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flush()
                result.append(.listItem(marker: "•", level: indent / 2, runs(String(trimmed.dropFirst(2).drop(while: \.isWhitespace)))))
            } else if let dot = trimmed.firstIndex(where: { $0 == "." || $0 == ")" }),
                      !trimmed[..<dot].isEmpty, trimmed[..<dot].allSatisfy(\.isNumber),
                      trimmed[dot...].dropFirst().first == " " {
                flush()
                let marker = String(trimmed[...dot])
                result.append(.listItem(marker: marker, level: indent / 2,
                                        runs(String(trimmed[trimmed.index(dot, offsetBy: 2)...].drop(while: \.isWhitespace)))))
            } else if trimmed == "---" || trimmed == "***" {
                flush()
                if let last = result.last, last != .gap { result.append(.gap) }
            } else {
                paragraph.append(trimmed)
            }
        }
        flush()
        while result.last == .gap { result.removeLast() }
        return result
    }

    /// `**strong**`, `__strong__` and `` `code` `` runs, also code inside strong text; single `*`/`_` emphasis
    /// loses its markers.
    public static func runs(_ text: String) -> [Run] {
        var result: [Run] = []
        var current = ""
        var index = text.startIndex
        func emit(_ run: Run) {
            if !current.isEmpty { result.append(.plain(current)); current = "" }
            result.append(run)
        }
        while index < text.endIndex {
            let rest = text[index...]
            if rest.hasPrefix("`"), let close = rest.dropFirst().firstIndex(of: "`") {
                emit(.code(String(rest[rest.index(after: rest.startIndex)..<close])))
                index = text.index(after: close)
            } else if rest.hasPrefix("**") || rest.hasPrefix("__"),
                      let close = rest.dropFirst(2).range(of: String(rest.prefix(2))) {
                let inner = String(rest[rest.index(rest.startIndex, offsetBy: 2)..<close.lowerBound])
                if inner.isEmpty { current += String(rest.prefix(2)); index = text.index(index, offsetBy: 2); continue }
                for run in runs(inner) {
                    if case .plain(let text) = run { emit(.strong(text)) } else { emit(run) }
                }
                index = close.upperBound
            } else if (rest.hasPrefix("*") || rest.hasPrefix("_")), rest.count > 2,
                      let next = rest.dropFirst().first, !next.isWhitespace,
                      let close = rest.dropFirst().firstIndex(of: rest.first!),
                      close > rest.index(after: rest.startIndex) {
                current += String(rest[rest.index(after: rest.startIndex)..<close])
                index = text.index(after: close)
            } else {
                current.append(text[index])
                index = text.index(after: index)
            }
        }
        if !current.isEmpty { result.append(.plain(current)) }
        return result
    }
}
