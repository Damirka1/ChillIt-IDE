import Foundation

public struct TextSearchOptions: Sendable, Equatable {
    public var caseSensitive: Bool
    public var wholeWord: Bool
    public var isRegex: Bool

    public init(caseSensitive: Bool = false, wholeWord: Bool = false, isRegex: Bool = false) {
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
        self.isRegex = isRegex
    }
}

/// A query ready to look for in lines of text: plain text, whole words or a regular expression.
public struct TextMatcher: @unchecked Sendable {
    public let query: String
    public let options: TextSearchOptions
    /// Nil for plain text, which needs none and is found faster without.
    private let regex: NSRegularExpression?

    /// Fails when the regular expression is not valid.
    public init(_ query: String, _ options: TextSearchOptions = .init()) throws {
        self.query = query
        self.options = options
        guard options.isRegex || options.wholeWord else { regex = nil; return }
        var pattern = options.isRegex ? query : NSRegularExpression.escapedPattern(for: query)
        if options.wholeWord { pattern = "(?<!\\w)(?:\(pattern))(?!\\w)" }
        var flags: NSRegularExpression.Options = [.anchorsMatchLines]
        if !options.caseSensitive { flags.insert(.caseInsensitive) }
        regex = try NSRegularExpression(pattern: pattern, options: flags)
    }

    /// Matches in one line, from left to right. Empty ones (`a*`) do not count.
    public func ranges(in line: String) -> [Range<String.Index>] {
        guard !query.isEmpty else { return [] }
        if regex != nil { return matches(in: line).map(\.range) }
        let compare: String.CompareOptions = options.caseSensitive ? [] : [.caseInsensitive]
        var ranges: [Range<String.Index>] = []
        var start = line.startIndex
        while start < line.endIndex, let range = line.range(of: query, options: compare, range: start..<line.endIndex) {
            ranges.append(range)
            start = range.upperBound
        }
        return ranges
    }

    /// Matches with what takes their place: `replacement` as it is, or with `$1` filled in for a regular expression.
    public func replacements(in line: String, with replacement: String) -> [(range: Range<String.Index>, text: String)] {
        guard options.isRegex, let regex else { return ranges(in: line).map { ($0, replacement) } }
        return matches(in: line).map { match in
            (match.range, regex.replacementString(for: match.result, in: line, offset: 0, template: replacement))
        }
    }

    /// Whether any line can match: most files of a project are ruled out with one look.
    func mayMatch(_ text: String, isCancelled: () -> Bool) -> Bool {
        guard let regex else { return true }
        var found = false
        withoutActuallyEscaping(isCancelled) { isCancelled in
            regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)) { result, _, stop in
                if result != nil { found = true }
                if found || isCancelled() { stop.pointee = true }
            }
        }
        return found
    }

    private func matches(in line: String) -> [(range: Range<String.Index>, result: NSTextCheckingResult)] {
        guard let regex else { return [] }
        return regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { result in
            guard result.range.length > 0, let range = Range(result.range, in: line) else { return nil }
            return (range, result)
        }
    }
}
