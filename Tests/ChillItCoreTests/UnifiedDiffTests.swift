import ChillItCore
import Foundation
import Testing

struct UnifiedDiffTests {
    @Test
    func parsesHunksLineNumbersAndCounts() {
        let raw = """
        diff --git a/Sources/App.swift b/Sources/App.swift
        index 1111111..2222222 100644
        --- a/Sources/App.swift
        +++ b/Sources/App.swift
        @@ -10,4 +10,5 @@ func greet() {
         let prefix = "Hi"
        -print("old")
        +print("new")
        +print("extra")
         return
        """
        let parsed = ParsedDiff.parse(raw)
        #expect(!parsed.isEmpty)
        #expect(!parsed.isNewFile)
        #expect(!parsed.isBinary)
        #expect(parsed.addedCount == 2)
        #expect(parsed.removedCount == 1)
        #expect(parsed.hunks.count == 1)

        let hunk = parsed.hunks[0]
        #expect(hunk.oldStart == 10)
        #expect(hunk.newStart == 10)
        #expect(hunk.context == "func greet() {")
        #expect(hunk.lines.count == 5)
        #expect(hunk.lines[0].oldNumber == 10 && hunk.lines[0].newNumber == 10)
        #expect(hunk.lines[1].kind == .removed && hunk.lines[1].oldNumber == 11 && hunk.lines[1].newNumber == nil)
        #expect(hunk.lines[2].kind == .added && hunk.lines[2].oldNumber == nil && hunk.lines[2].newNumber == 11)
        #expect(hunk.lines[3].kind == .added && hunk.lines[3].newNumber == 12)
        #expect(hunk.lines[4].oldNumber == 12 && hunk.lines[4].newNumber == 13)
        // Paired modified line ("old" -> "new") gets an inline changed range.
        #expect(hunk.lines[1].changedRange == 7..<10)
        #expect(hunk.lines[2].changedRange == 7..<10)
        // Extra added line has no removed counterpart.
        #expect(hunk.lines[3].changedRange == nil)
    }

    @Test
    func alignsSplitRowsWithEmptyPlaceholders() {
        let raw = """
        @@ -1,2 +1,4 @@
         same
        -oldLine
        +newLineA
        +newLineB
        +newLineC
        """
        let parsed = ParsedDiff.parse(raw)
        let (rows, hunkIndices) = parsed.splitRows()
        #expect(hunkIndices == [0])
        // 1 hunk header + 1 context + 3 paired rows
        #expect(rows.count == 5)
        if case .pair(let left, let right) = rows[2] {
            #expect(left.kind == .removed && left.text == "oldLine")
            #expect(right.kind == .added && right.text == "newLineA")
        } else {
            Issue.record("Expected pair row at index 2")
        }
        if case .pair(let left, let right) = rows[3] {
            #expect(left.kind == .empty && left.lineNumber == nil)
            #expect(right.kind == .added && right.text == "newLineB")
        } else {
            Issue.record("Expected pair row at index 3")
        }
    }

    @Test
    func detectsNewAndBinaryFiles() {
        let newDiff = "new file: foo.txt\n@@ -0,0 +1,2 @@\n+hello\n+world\n"
        let parsedNew = ParsedDiff.parse(newDiff)
        #expect(parsedNew.isNewFile)
        #expect(parsedNew.addedCount == 2)
        #expect(parsedNew.removedCount == 0)

        let binaryDiff = "diff --git a/img.png b/img.png\nBinary files a/img.png and b/img.png differ\n"
        let parsedBin = ParsedDiff.parse(binaryDiff)
        #expect(parsedBin.isBinary)
        #expect(!parsedBin.isEmpty)
    }
}
