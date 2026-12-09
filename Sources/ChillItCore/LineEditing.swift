import Foundation

/// Line-based editing commands (comment, duplicate, delete, move) as pure
/// functions over an array of lines, so the editor can apply them as one
/// undoable replacement.
public enum LineEditing {
    /// The result of a command: the new text of `range` (lines of the original
    /// document) and the lines to select afterwards, in new-document numbering.
    public struct Edit: Equatable, Sendable {
        /// Lines of the original document that are replaced.
        public let range: ClosedRange<Int>
        public let replacement: [String]
        public let selection: ClosedRange<Int>
        /// Column shift of the caret on its line (for comment toggling).
        public let caretShift: Int
    }

    /// Brackets and quotes typing closes, and characters after which Enter indents,
    /// for a file. Plain text and Markdown get none.
    public static func typingRules(fileName: String) -> (pairs: [Character: Character], indentAfter: Set<Character>) {
        let language = SourceLanguage(fileName: fileName)
        let ext = (fileName as NSString).pathExtension.lowercased()
        let isCode = language != .plainText && language != .markdown
            || commentPrefix(fileName: fileName) != nil && !["yml", "yaml", "toml", "ini", "conf", "properties"].contains(ext)
        guard isCode else { return ([:], []) }
        var pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}", "\"": "\""]
        // Single quotes delimit strings or characters, except in Swift where they are rare.
        if language != .swift { pairs["'"] = "'" }
        if language == .json { pairs["'"] = nil }
        var indentAfter: Set<Character> = ["{", "(", "["]
        if language == .python { indentAfter.insert(":") }
        return (pairs, indentAfter)
    }

    /// Line comment marker for a file, also for files without syntax colouring.
    public static func commentPrefix(fileName: String) -> String? {
        if let prefix = SourceLanguage(fileName: fileName).lineComment { return prefix }
        let name = (fileName as NSString).lastPathComponent.lowercased()
        let ext = (name as NSString).pathExtension
        if ["makefile", "dockerfile", "gemfile", "podfile", ".gitignore", ".env"].contains(name) { return "#" }
        switch ext {
        case "sh", "bash", "zsh", "fish", "yml", "yaml", "toml", "rb", "pl", "r", "cmake", "ps1", "conf", "ini", "properties":
            return ext == "ini" ? ";" : "#"
        case "js", "mjs", "cjs", "ts", "tsx", "jsx", "go", "rs", "gradle", "dart", "scala", "groovy", "proto", "zig":
            return "//"
        case "lua", "sql", "hs":
            return "--"
        default:
            return nil
        }
    }

    /// Comments every line in `range`, or uncomments them when all non-blank ones
    /// are already comments. Markers go at the smallest indentation, followed by a space.
    public static func toggleComment(_ lines: [String], range: ClosedRange<Int>, prefix: String) -> Edit {
        let range = clamp(range, count: lines.count)
        let block = Array(lines[range])
        let nonBlank = block.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let uncomment = !nonBlank.isEmpty
            && nonBlank.allSatisfy { $0.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix(prefix) }
        var replacement: [String] = []
        var shift = 0
        if uncomment {
            for line in block {
                let indent = line.prefix(while: { $0 == " " || $0 == "\t" })
                var rest = line.dropFirst(indent.count)
                guard rest.hasPrefix(prefix) else { replacement.append(line); continue }
                rest = rest.dropFirst(prefix.count)
                var removed = prefix.count
                if rest.first == " " { rest = rest.dropFirst(); removed += 1 }
                if replacement.isEmpty { shift = -removed }
                replacement.append(String(indent) + rest)
            }
        } else {
            let indent = nonBlank.map { $0.prefix(while: { $0 == " " || $0 == "\t" }).count }.min() ?? 0
            for line in block {
                if line.trimmingCharacters(in: .whitespaces).isEmpty, block.count > 1 {
                    replacement.append(line)
                    continue
                }
                let padded = line.count < indent ? line + String(repeating: " ", count: indent - line.count) : line
                let head = padded.prefix(indent)
                replacement.append(String(head) + prefix + " " + padded.dropFirst(indent))
            }
            shift = prefix.count + 1
        }
        return Edit(range: range, replacement: replacement, selection: range, caretShift: shift)
    }

    /// Inserts a copy of the lines below them and selects the copy.
    public static func duplicate(_ lines: [String], range: ClosedRange<Int>) -> Edit {
        let range = clamp(range, count: lines.count)
        let block = Array(lines[range])
        return Edit(range: range, replacement: block + block,
                    selection: (range.upperBound + 1)...(range.upperBound + block.count), caretShift: 0)
    }

    /// Removes the lines; the caret goes to the line that takes their place.
    public static func delete(_ lines: [String], range: ClosedRange<Int>) -> Edit {
        let range = clamp(range, count: lines.count)
        if range.count == lines.count {
            return Edit(range: range, replacement: [""], selection: 0...0, caretShift: 0)
        }
        // Deleting the last lines joins the previous line's end instead.
        if range.upperBound == lines.count - 1 {
            let previous = range.lowerBound - 1
            return Edit(range: previous...range.upperBound, replacement: [lines[previous]],
                        selection: previous...previous, caretShift: 0)
        }
        return Edit(range: range.lowerBound...(range.upperBound + 1), replacement: [lines[range.upperBound + 1]],
                    selection: range.lowerBound...range.lowerBound, caretShift: 0)
    }

    /// Swaps the lines with the one above or below; nil at the document's edge.
    public static func move(_ lines: [String], range: ClosedRange<Int>, up: Bool) -> Edit? {
        let range = clamp(range, count: lines.count)
        let block = Array(lines[range])
        if up {
            guard range.lowerBound > 0 else { return nil }
            let above = range.lowerBound - 1
            return Edit(range: above...range.upperBound, replacement: block + [lines[above]],
                        selection: above...(range.upperBound - 1), caretShift: 0)
        }
        guard range.upperBound < lines.count - 1 else { return nil }
        let below = range.upperBound + 1
        return Edit(range: range.lowerBound...below, replacement: [lines[below]] + block,
                    selection: (range.lowerBound + 1)...below, caretShift: 0)
    }

    /// Parses "line" or "line:column" (1-based) into 0-based values.
    public static func parseLocation(_ text: String) -> (line: Int, column: Int)? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let line = Int(parts[0]), line >= 1 else { return nil }
        if parts.count == 2 {
            guard let column = Int(parts[1]), column >= 1 else { return nil }
            return (line - 1, column - 1)
        }
        return (line - 1, 0)
    }

    private static func clamp(_ range: ClosedRange<Int>, count: Int) -> ClosedRange<Int> {
        let last = max(0, count - 1)
        let lower = min(max(0, range.lowerBound), last)
        return lower...min(max(lower, range.upperBound), last)
    }
}
