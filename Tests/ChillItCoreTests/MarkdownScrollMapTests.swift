import ChillItCore
import Testing

struct MarkdownScrollMapTests {
    @Test func followsBlockHeightsInBothDirections() {
        let map = MarkdownScrollMap(anchors: [
            .init(sourceLine: 0, previewOffset: 0),
            .init(sourceLine: 5, previewOffset: 100),
            .init(sourceLine: 6, previewOffset: 600), // A tall image occupies a single source line.
            .init(sourceLine: 8, previewOffset: 640)
        ])
        #expect(map.previewOffset(forSourceLine: 5.5) == 350)
        #expect(map.sourceLine(forPreviewOffset: 350) == 5.5)
        #expect(map.previewOffset(forSourceLine: 7) == 620)
        #expect(map.sourceLine(forPreviewOffset: 620) == 7)
    }
    @Test func handlesHiddenSyntaxAndRepeatedBlockRows() {
        let map = MarkdownScrollMap(anchors: [
            .init(sourceLine: 2, previewOffset: 30),
            .init(sourceLine: 2, previewOffset: 50), // A table divider shares its row's source line.
            .init(sourceLine: 3, previewOffset: 30), // Hidden fence or table syntax has no height.
            .init(sourceLine: 4, previewOffset: 60)
        ])
        #expect(map.previewOffset(forSourceLine: 2) == 30)
        #expect(map.sourceLine(forPreviewOffset: 30) == 3)
        #expect(map.sourceLine(forPreviewOffset: 45) == 3.5)
    }
    @Test func clampsOutsideDocumentAndHandlesEmptyMap() {
        let empty = MarkdownScrollMap(anchors: [])
        #expect(empty.previewOffset(forSourceLine: 9) == 0)
        #expect(empty.sourceLine(forPreviewOffset: 90) == 0)
        let map = MarkdownScrollMap(anchors: [.init(sourceLine: 10, previewOffset: 200)])
        #expect(map.previewOffset(forSourceLine: -1) == 0)
        #expect(map.previewOffset(forSourceLine: 100) == 200)
        #expect(map.sourceLine(forPreviewOffset: 1000) == 10)
        #expect(map.sourceLine(forPreviewOffset: .nan) == 0)
    }
}
