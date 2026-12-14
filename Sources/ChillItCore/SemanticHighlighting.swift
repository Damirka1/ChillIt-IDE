import Foundation

public struct SemanticHighlighting: Sendable {
    static let roles: [String: SyntaxRole] = [
        "namespace": .namespace, "class": .type, "type": .type, "interface": .interface,
        "struct": .structure, "enum": .enumeration, "enumMember": .constant,
        "typeParameter": .typeParameter, "parameter": .parameter, "variable": .variable,
        "function": .function, "method": .function, "property": .property, "field": .field,
        "event": .event, "decorator": .attribute, "macro": .attribute, "keyword": .keyword,
        "constant": .constant, "stringEscapeCharacter": .constant,
        "jsonPropertyName": .property, "jsonString": .string, "jsonNumber": .number,
        "jsonKeyword": .keyword, "jsonComment": .comment,
        "comment": .comment, "string": .string, "number": .number, "modifier": .keyword
    ]

    private struct Span: Sendable, Equatable {
        let range: Range<Int>
        let role: SyntaxRole
    }
    private let rows: [String: [Span]]

    init(text: String, data: [JSONValue], types: [String], modifiers: [String]) {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
        var byLine: [Int: [Span]] = [:]
        let readonly = modifiers.firstIndex(of: "readonly").map { 1 << $0 } ?? 0
        var row = 0, start = 0
        for i in stride(from: 0, to: data.count - data.count % 5, by: 5) {
            guard let delta = data[i].intValue, delta >= 0, delta < lines.count - row,
                  let column = data[i+1].intValue, column >= 0, column <= Int(Int32.max),
                  let length = data[i+2].intValue, length > 0, length <= Int(Int32.max) else { break }
            row += delta
            start = delta == 0 ? start + column : column
            guard let kind = data[i+3].intValue, types.indices.contains(kind),
                  var role = Self.roles[types[kind]], start >= (byLine[row]?.last?.range.upperBound ?? 0)
            else { continue }
            if (role == .variable || role == .field), (data[i+4].intValue ?? 0) & readonly != 0 {
                role = .constant
            }
            byLine[row, default: []].append(Span(range: start..<(start + length), role: role))
        }
        // AlloyUI passes only line text to the highlighter. Never reuse a
        // classification if the same text has different meanings in this file.
        var index: [String: [Span]] = [:]
        for (row, spans) in byLine { index[String(lines[row])] = spans }
        for (row, line) in lines.enumerated() {
            let key = String(line)
            if let spans = index[key], spans != byLine[row] { index[key] = nil }
        }
        rows = index
    }

    public func tokens(for line: String, language: SourceLanguage) -> [SyntaxToken] {
        let base = SyntaxTokenizer.tokenize(line, language: language)
        guard let spans = rows[line] else { return base }
        var result: [SyntaxToken] = []
        var offset = 0, index = 0
        for token in base {
            for character in token.text {
                while index < spans.count && spans[index].range.upperBound <= offset { index += 1 }
                let end = offset + character.utf16.count
                let role = index < spans.count && spans[index].range.contains(offset)
                    && end <= spans[index].range.upperBound ? spans[index].role : token.role
                if result.last?.role == role && result.last?.underline == token.underline {
                    result[result.count - 1].text.append(character)
                } else {
                    result.append(SyntaxToken(String(character), role, underline: token.underline))
                }
                offset = end
            }
        }
        return result
    }
}
