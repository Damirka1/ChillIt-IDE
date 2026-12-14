import ChillItCore
import Foundation
import Testing

@Suite("MultiCursorTests")
struct MultiCursorTests {
    @Test func insertsAcrossMultipleCursorsInSingleUndoStep() {
        var buf = MultiCursorBuffer(
            text: "let a = 1\nlet b = 2\nlet c = 3",
            cursors: [.init(offset: 4), .init(offset: 14), .init(offset: 24)]
        )
        buf.insert("my_")
        #expect(buf.text == "let my_a = 1\nlet my_b = 2\nlet my_c = 3")
        #expect(buf.cursors.map(\.offset) == [7, 20, 33])

        // Single undo restores the entire batch and original cursor positions.
        buf.undo()
        #expect(buf.text == "let a = 1\nlet b = 2\nlet c = 3")
        #expect(buf.cursors.map(\.offset) == [4, 14, 24])

        buf.redo()
        #expect(buf.text == "let my_a = 1\nlet my_b = 2\nlet my_c = 3")
    }

    @Test func replacesSelectionsAndDeletesBackwardMergingOverlaps() {
        let text = "foo bar foo"
        let hits = MultiCursorBuffer.allOccurrences(of: "foo", in: text)
        #expect(hits == [0..<3, 8..<11])

        var buf = MultiCursorBuffer(
            text: text,
            cursors: hits.map { .init(offset: $0.upperBound, anchor: $0.lowerBound) }
        )
        #expect(buf.copySelectedText() == "foo\nfoo")

        buf.insert("baz")
        #expect(buf.text == "baz bar baz")

        // Overlapping cursors merge cleanly.
        let overlap = MultiCursorBuffer(
            text: "abcdef",
            cursors: [.init(offset: 3, anchor: 1), .init(offset: 5, anchor: 2)]
        )
        #expect(overlap.cursors.count == 1)
        #expect(overlap.cursors[0].range == 1..<5)

        // Backspace across newline joins lines and merges colliding cursors.
        var nl = MultiCursorBuffer(
            text: "abc\ndef",
            cursors: [.init(offset: 3), .init(offset: 4)]
        )
        nl.deleteBackward()
        #expect(nl.text == "abdef")
        #expect(nl.cursors.count == 1)
        #expect(nl.cursors[0].offset == 2)
    }

    @Test func pastesLinePerCursorWhenCountMatchesOtherwiseFullText() {
        var matching = MultiCursorBuffer(
            text: "a = \nb = \nc = ",
            cursors: [.init(offset: 4), .init(offset: 9), .init(offset: 14)]
        )
        matching.paste("10\n20\n30")
        #expect(matching.text == "a = 10\nb = 20\nc = 30")

        var mismatch = MultiCursorBuffer(
            text: "x = \ny = ",
            cursors: [.init(offset: 4), .init(offset: 9)]
        )
        mismatch.paste("42")
        #expect(mismatch.text == "x = 42\ny = 42")
    }

    @Test func multiCursorSettingRoundTrips() throws {
        var settings = EditorSettings()
        #expect(settings.multiCursorEnabled == true)
        settings.multiCursorEnabled = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.multiCursorEnabled == false)
    }
}
