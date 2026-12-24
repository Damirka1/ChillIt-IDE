import Foundation

/// The part of Markdown chat answers use outside code blocks: headings, lists, quotes, tables,
/// `**strong**` and `` `code` `` runs. Fenced code is split off before this.
public enum AIMarkdown {
    public enum Run: Equatable, Sendable {
        case plain(String)
        case strong(String)
        case code(String)
    }

    public enum Block: Equatable, Sendable {
        case heading(level: Int, [Run])
        case paragraph([Run])
        /// `marker` is "•" for bullets or "3." for numbered items; `level` counts the lists around this one.
        case listItem(marker: String, level: Int, [Run])
        case quote([Run])
        /// The first row holds the titles; every row has as many cells as it.
        case table([[[Run]]])
        case gap
    }

    public static func blocks(_ text: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = [], quote: [String] = []
        /// How far the lists around the current line are indented.
        var lists: [Int] = []
        func flush() {
            if !paragraph.isEmpty { result.append(.paragraph(runs(paragraph.joined(separator: "\n")))) }
            if !quote.isEmpty { result.append(.quote(runs(quote.joined(separator: "\n")))) }
            paragraph.removeAll()
            quote.removeAll()
        }
        func gap() {
            flush()
            if let last = result.last, last != .gap { result.append(.gap) }
        }
        func item(_ marker: String, _ indent: Int, _ text: Substring) {
            flush()
            while let last = lists.last, last > indent { lists.removeLast() }
            if lists.last != indent { lists.append(indent) }
            result.append(.listItem(marker: marker, level: lists.count - 1, runs(String(text.drop(while: \.isWhitespace)))))
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        while index < lines.count {
            let line = lines[index], trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1
            if trimmed.isEmpty {
                gap()
                continue
            }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            if trimmed.hasPrefix("#"), let space = trimmed.firstIndex(of: " "),
               trimmed[..<space].allSatisfy({ $0 == "#" }) {
                flush()
                lists.removeAll()
                result.append(.heading(level: trimmed.distance(from: trimmed.startIndex, to: space),
                                       runs(String(trimmed[trimmed.index(after: space)...]))))
            } else if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                lists.removeAll()
                gap()
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                item("•", indent, trimmed.dropFirst(2))
            } else if let dot = trimmed.firstIndex(where: { $0 == "." || $0 == ")" }),
                      !trimmed[..<dot].isEmpty, trimmed[..<dot].allSatisfy(\.isNumber),
                      trimmed[dot...].dropFirst().first == " " {
                item(String(trimmed[...dot]), indent, trimmed[trimmed.index(after: dot)...])
            } else if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty { flush() }
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
            } else if trimmed.contains("|"), lines.indices.contains(index), isTableRule(lines[index]) {
                flush()
                let titles = cells(trimmed)
                var rows = [titles]
                index += 1
                while index < lines.count, lines[index].contains("|") {
                    let row = cells(lines[index].trimmingCharacters(in: .whitespaces))
                    rows.append(titles.indices.map { row.indices.contains($0) ? row[$0] : [] })
                    index += 1
                }
                result.append(.table(rows))
            } else {
                if !quote.isEmpty { flush() }
                if indent == 0 { lists.removeAll() }
                paragraph.append(trimmed)
            }
        }
        flush()
        while result.last == .gap { result.removeLast() }
        return result
    }

    /// The line below the titles of a table, e.g. `|---|:-:|`.
    private static func isTableRule(_ line: String) -> Bool {
        line.contains("-") && line.contains("|") && line.allSatisfy { "|:- \t".contains($0) }
    }

    /// The cells of `| a | b |`. A bar inside code or after a backslash belongs to its cell.
    private static func cells(_ line: String) -> [[Run]] {
        var result: [String] = [], cell = "", isCode = false, isEscaped = false
        for character in line {
            if character == "|", !isCode, !isEscaped {
                result.append(cell)
                cell = ""
                continue
            }
            if character == "|", isEscaped { cell.removeLast() }
            if character == "`" { isCode.toggle() }
            isEscaped = character == "\\"
            cell.append(character)
        }
        result.append(cell)
        if line.hasPrefix("|") { result.removeFirst() }
        if line.hasSuffix("|"), !line.hasSuffix("\\|"), !result.isEmpty { result.removeLast() }
        return result.map { runs($0.trimmingCharacters(in: .whitespaces)) }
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
