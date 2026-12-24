import AlloyUI
import Foundation

/// A piece of drawn text that can be selected with the mouse.
struct SelectableText {
    let widget: TextWidget
    /// Finds the same piece again after its widgets were made anew.
    let key: Int
    /// Not part of the widget, e.g. the bullet of a list item.
    var prefix = ""
    /// Starts a new paragraph when copied.
    var startsParagraph = false
    /// What stands between this piece and the one before it in the same message; nil leaves it to `startsParagraph`.
    var separator: String?
    /// One line of text, selected in its whole height.
    var isLine: Bool { !widget.wrapsContent && !widget.string.contains("\n") }
}

/// Where the characters of a text widget are, in its own coordinates.
struct TextGeometry {
    private let widget: TextWidget
    private let lines: [TextRenderer.WrappedLine]
    private let lineHeight: CGFloat
    private let top: CGFloat
    private let length: Int

    init(_ widget: TextWidget) {
        self.widget = widget
        let renderer = widget.textRenderer
        let scale = CGFloat(widget.fontSize) / CGFloat(renderer.pointSize)
        lineHeight = CGFloat(renderer.lineHeight) * scale
        length = widget.string.count
        let width = widget.wrapsContent ? widget.frame.width / scale : .greatestFiniteMagnitude
        lines = renderer.wrappedLineLayout(widget.string, maxWidth: width)
        top = widget.wrapsContent || lines.count > 1 ? 0 : max(0, (widget.frame.height - lineHeight) / 2)
    }

    /// The character boundary nearest to a point; above the text it is the start, below it the end.
    func offset(at point: CGPoint) -> Int {
        guard point.y >= top else { return 0 }
        let index = Int((point.y - top) / lineHeight)
        guard lines.indices.contains(index) else { return length }
        let line = lines[index], characters = Array(line.text)
        var low = 0, high = characters.count
        // The last character whose middle is left of the point.
        while low < high {
            let middle = (low + high) / 2
            let start = widget.width(of: String(characters[..<middle])), end = widget.width(of: String(characters[...middle]))
            if point.x >= (start + end) / 2 { low = middle + 1 } else { high = middle }
        }
        return line.start + low
    }

    func rects(for range: Range<Int>) -> [CGRect] {
        lines.enumerated().compactMap { index, line in
            let characters = Array(line.text)
            let from = max(0, range.lowerBound - line.start), to = min(characters.count, range.upperBound - line.start)
            guard from < to else { return nil }
            let x = widget.width(of: String(characters[..<from]))
            return CGRect(x: x, y: top + CGFloat(index) * lineHeight,
                          width: widget.width(of: String(characters[..<to])) - x, height: lineHeight)
        }
    }

    /// The word, or the run of other characters, at an offset.
    static func word(in text: String, at offset: Int) -> Range<Int> {
        let characters = Array(text)
        guard !characters.isEmpty else { return 0..<0 }
        let index = min(max(0, offset), characters.count - 1)
        func kind(_ c: Character) -> Int { c.isLetter || c.isNumber || c == "_" ? 0 : c.isNewline ? 1 : c.isWhitespace ? 2 : 3 }
        let wanted = kind(characters[index])
        var low = index, high = index + 1
        while low > 0, kind(characters[low - 1]) == wanted { low -= 1 }
        while high < characters.count, kind(characters[high]) == wanted { high += 1 }
        return low..<high
    }
}
