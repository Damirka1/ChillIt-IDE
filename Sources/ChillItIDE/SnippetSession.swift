import AlloyUI
import ChillItCore
import Foundation

/// Tab goes from one place of an inserted template to the next until the last one.
final class SnippetSession {
    private(set) weak var editor: CodeEditorWidget?
    private var stops: [[Range<Int>]]
    private var current = 0
    private var length: Int

    /// Puts the template in place of `range`. Nil when there is nothing to fill in: the caret is at its place already.
    static func insert(_ snippet: CodeSnippet, in range: Range<Int>, of editor: CodeEditorWidget) -> SnippetSession? {
        editor.replaceCharacters(in: range, with: snippet.text, recordUndo: true)
        let session = SnippetSession(editor, snippet.stops.map { $0.map { $0.lowerBound + range.lowerBound..<$0.upperBound + range.lowerBound } })
        session.select()
        return session.stops.count > 1 ? session : nil
    }

    private init(_ editor: CodeEditorWidget, _ stops: [[Range<Int>]]) {
        self.editor = editor
        self.stops = stops
        length = editor.text.count
    }

    private func select() {
        guard let editor, let range = stops[current].first else { return }
        editor.select(from: editor.position(forCharacterIndex: range.lowerBound), to: editor.position(forCharacterIndex: range.upperBound))
    }

    /// Whether the caret is still at the place being filled in.
    var isActive: Bool {
        guard let editor, let range = stops[current].first else { return false }
        return editor.caretIndex >= range.lowerBound && editor.caretIndex <= range.upperBound + editor.text.count - length
    }

    /// False when it is over and the key has its usual meaning.
    func move(_ delta: Int) -> Bool {
        guard isActive, let editor else { return false }
        if current + delta < 0 { return true }
        settle(editor)
        current += delta
        select()
        return true
    }

    var isLast: Bool { current == stops.count - 1 }

    /// Takes in what was typed, and gives the same text to the other places of this stop.
    private func settle(_ editor: CodeEditorWidget) {
        let now = editor.text
        let old = stops[current][0], grown = now.count - length
        shift(from: old, by: grown, keeping: 0)
        length = now.count
        guard grown != 0 || stops[current].count > 1 else { return }
        let characters = Array(now), range = stops[current][0]
        guard range.lowerBound >= 0, range.upperBound <= characters.count else { return }
        let text = String(characters[range])
        for index in stops[current].indices.dropFirst() {
            let place = stops[current][index]
            guard place.upperBound <= length, String(Array(editor.text)[place]) != text else { continue }
            editor.replaceCharacters(in: place, with: text, recordUndo: true)
            shift(from: place, by: text.count - place.count, keeping: index)
            length += text.count - place.count
        }
    }

    /// `place` grew: it and what is around it get longer, what is after it moves.
    private func shift(from place: Range<Int>, by delta: Int, keeping index: Int) {
        guard delta != 0 else { return }
        for stop in stops.indices {
            for i in stops[stop].indices {
                let range = stops[stop][i]
                if stop == current, i == index {
                    stops[stop][i] = range.lowerBound..<max(range.lowerBound, range.upperBound + delta)
                } else if range.lowerBound >= place.upperBound {
                    stops[stop][i] = range.lowerBound + delta..<range.upperBound + delta
                } else if range.lowerBound <= place.lowerBound, range.upperBound >= place.upperBound {
                    stops[stop][i] = range.lowerBound..<max(range.lowerBound, range.upperBound + delta)
                } else if range.lowerBound > place.lowerBound {
                    // It was inside the text that was typed over.
                    stops[stop][i] = place.lowerBound..<place.lowerBound
                }
            }
        }
    }
}
