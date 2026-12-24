import Foundation

/// Breaks text in several fonts into lines. A word may change its font in the middle and still stays whole.
public enum TextFlow {
    public struct Run: Equatable, Sendable {
        public var text: String
        public var font: Int
        /// Anything the caller wants back with the text, e.g. its color.
        public var tag: Int

        public init(_ text: String, font: Int, tag: Int = 0) {
            self.text = text
            self.font = font
            self.tag = tag
        }
    }

    /// A part of a line in one font.
    public struct Piece: Equatable, Sendable {
        public var runs: [Run]
        public var line: Int
        public var x: Double
        public var width: Double
        /// Line breaks of the text itself right before this piece; 0 where only the width broke the line.
        public var breaks: Int

        public var text: String { runs.map(\.text).joined() }
        public var font: Int { runs[0].font }
    }

    public struct Result: Equatable, Sendable {
        public var pieces: [Piece] = []
        public var lines = 1
        /// How wide the widest word is: less room than that breaks it.
        public var word = 0.0
        /// Where the longest line ends.
        public var width: Double { pieces.map { $0.x + $0.width }.max() ?? 0 }
    }

    private enum Kind { case ink, space, newline }

    private struct Token {
        var text: String
        var run: Int
        var kind: Kind
        var width = 0.0
        /// The first or last of a run that has room on its sides.
        var lead = 0.0
        var trail = 0.0
    }

    /// `padding` is the room at both ends of a run in a font, for a background that is wider than its text.
    /// With `hanging` a line that does not fit goes on that much further right than it began, as code does.
    public static func lines(_ runs: [Run], width: Double, hanging: Double? = nil, padding: (Int) -> Double = { _ in 0 },
                             measure: (String, Int) -> Double) -> Result {
        let tokens = tokens(runs, padding: padding, measure: measure)
        var result = Result()
        var x = 0.0, breaks = 0
        /// The run the last piece came from; a run with padding never joins its neighbour.
        var lastRun = -1
        /// Whether the line has more than its indentation, and how wide that is.
        var hasInk = false, indentation = 0.0

        func wrap() {
            result.lines += 1
            x = hanging.map { min(indentation + $0, width / 2) } ?? 0
            hasInk = false
        }
        func place(_ token: Token, _ text: String, _ textWidth: Double, lead: Double) {
            let run = runs[token.run]
            let side = padding(run.font)
            // A padded run that goes on in the next line starts there with its room again.
            x += !hasInk && side > 0 ? side : lead
            if breaks == 0, let last = result.pieces.last, last.line == result.lines - 1, last.font == run.font,
               side == 0 || lastRun == token.run {
                let index = result.pieces.count - 1
                if result.pieces[index].runs.last?.tag == run.tag {
                    result.pieces[index].runs[result.pieces[index].runs.count - 1].text += text
                } else {
                    result.pieces[index].runs.append(Run(text, font: run.font, tag: run.tag))
                }
                result.pieces[index].width += textWidth
            } else {
                result.pieces.append(Piece(runs: [Run(text, font: run.font, tag: run.tag)], line: result.lines - 1, x: x, width: textWidth, breaks: breaks))
                breaks = 0
            }
            lastRun = token.run
            x += textWidth
        }

        var index = 0
        while index < tokens.count {
            switch tokens[index].kind {
            case .newline:
                result.lines += 1
                x = 0
                indentation = 0
                hasInk = false
                breaks += 1
                index += 1
            case .space:
                // Spaces at the end of a line hang over the edge.
                place(tokens[index], tokens[index].text, tokens[index].width, lead: tokens[index].lead)
                x += tokens[index].trail
                if !hasInk { indentation = x }
                index += 1
            case .ink:
                var end = index
                while end < tokens.count, tokens[end].kind == .ink { end += 1 }
                let word = tokens[index..<end]
                let whole = word.reduce(0) { $0 + $1.lead + $1.width + $1.trail }
                result.word = max(result.word, whole)
                if hasInk, x + whole > width { wrap() }
                for token in word {
                    if x + token.lead + token.width + token.trail <= width {
                        place(token, token.text, token.width, lead: token.lead)
                        hasInk = true
                    } else {
                        var rest = Array(token.text), lead = token.lead
                        while !rest.isEmpty {
                            var count = 0, taken = 0.0
                            while count < rest.count {
                                let next = measure(String(rest[count]), runs[token.run].font)
                                if x + lead + taken + next > width, count > 0 || hasInk { break }
                                taken += next
                                count += 1
                            }
                            if count == 0 { wrap(); continue }
                            place(token, String(rest[..<count]), taken, lead: lead)
                            hasInk = true
                            lead = 0
                            rest.removeFirst(count)
                            if !rest.isEmpty { wrap() }
                        }
                    }
                    x += token.trail
                }
                index = end
            }
        }
        return result
    }

    /// The widths of the columns of a table in `width`. Narrow columns keep their natural width and the wide ones share the rest,
    /// but none gets less than its minimum while the minimums fit.
    public static func columns(natural: [Double], minimum: [Double], width: Double) -> [Double] {
        guard natural.reduce(0, +) > width else { return natural }
        let fits = minimum.reduce(0, +) <= width
        let low = fits ? minimum : minimum.map { _ in 0 }, high = fits ? natural : minimum
        func widths(_ level: Int) -> [Double] { zip(low, high).map { max($0, min($1, Double(level))) } }
        // The most a column may take so that all of them still fit.
        var from = 0, to = Int(max(0, width)) + 1
        while to - from > 1 {
            let middle = (from + to) / 2
            if widths(middle).reduce(0, +) <= width { from = middle } else { to = middle }
        }
        return widths(from)
    }

    private static func tokens(_ runs: [Run], padding: (Int) -> Double, measure: (String, Int) -> Double) -> [Token] {
        var tokens: [Token] = []
        for (index, run) in runs.enumerated() {
            let first = tokens.count
            var text = "", kind = Kind.ink
            func flush() {
                guard !text.isEmpty else { return }
                tokens.append(Token(text: text, run: index, kind: kind, width: measure(text, run.font)))
                text = ""
            }
            for character in run.text {
                if character.isNewline {
                    flush()
                    tokens.append(Token(text: "\n", run: index, kind: .newline))
                    continue
                }
                let next: Kind = character == " " || character == "\t" ? .space : .ink
                if next != kind { flush() }
                kind = next
                text.append(character)
            }
            flush()
            let side = padding(run.font)
            if side > 0, tokens.count > first {
                tokens[first].lead = side
                tokens[tokens.count - 1].trail = side
            }
        }
        return tokens
    }
}
