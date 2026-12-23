import Foundation
import Testing
@testable import ChillItCore

@Suite("GitInlineDiffTests")
struct GitInlineDiffTests {
    @Test func detectsAddedModifiedAndDeletedHunks() {
        let base = ["a", "b", "c", "d", "e", "f"].joined(separator: "\n") + "\n"
        let current = ["a", "B_mod", "c", "e", "f", "g_add"].joined(separator: "\n") + "\n"

        let hunks = GitInlineDiff.computeHunks(baseText: base, currentText: current)
        #expect(hunks.count == 3)
        #expect(hunks[0].kind == .modified)
        #expect(hunks[0].oldLines == ["b"])
        #expect(hunks[0].newLines == ["B_mod"])
        #expect(hunks[1].kind == .deleted)
        #expect(hunks[1].oldLines == ["d"])
        #expect(hunks[2].kind == .added)
        #expect(hunks[2].newLines == ["g_add"])
    }

    @Test func finalLineBreakIsNoChange() {
        #expect(GitInlineDiff.computeHunks(baseText: "a\nb\n", editorLines: ["a", "b", ""]).isEmpty)
        #expect(GitInlineDiff.computeHunks(baseText: "a\nb", editorLines: ["a", "b"]).isEmpty)
        #expect(GitInlineDiff.computeHunks(baseText: "a\nb\n", editorLines: ["a", "b", "", ""]).map(\.newLineRange) == [2..<3])
    }

    @Test func rollsBackIndividualHunksInBuffer() {
        let base = ["one", "two", "three", "four"].joined(separator: "\n") + "\n"
        let currentLines = ["one", "TWO", "three", "four", "five"]
        let hunks = GitInlineDiff.computeHunks(baseText: base, currentText: currentLines.joined(separator: "\n") + "\n")
        #expect(hunks.count == 2)

        let afterRollbackMod = GitInlineDiff.rollbackHunk(hunks[0], in: currentLines)
        #expect(afterRollbackMod == ["one", "two", "three", "four", "five"])

        let afterRollbackAdd = GitInlineDiff.rollbackHunk(hunks[1], in: currentLines)
        #expect(afterRollbackAdd == ["one", "TWO", "three", "four"])
    }

    @Test func stagesSingleHunkWithGitApplyCached() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chillit-git-hunk-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let git = try GitClient.initializeRepository(at: dir)
        _ = try ProcessRunner.run("git", ["config", "user.email", "dev@example.com"], in: dir)
        _ = try ProcessRunner.run("git", ["config", "user.name", "Dev"], in: dir)

        let file = dir.appendingPathComponent("sample.txt")
        let initial = "l1\nl2\nl3\nl4\nl5\nl6\n"
        try Data(initial.utf8).write(to: file)
        try git.commit(message: "init", paths: ["sample.txt"])

        let modified = "l1\nL2\nl3\nl4\nl5\nL6\n"
        try Data(modified.utf8).write(to: file)

        let hunks = GitInlineDiff.computeHunks(baseText: initial, currentText: modified)
        #expect(hunks.count == 2)

        // Stage only the first hunk.
        let patch = GitInlineDiff.stagePatch(for: hunks[0], path: "sample.txt")
        try git.stagePatch(patch)

        let stagedContent = try git.fileContent(at: "", path: "sample.txt")
        #expect(stagedContent == "l1\nL2\nl3\nl4\nl5\nl6\n")
    }

    @Test func stagesSecondHunkCleanlyAfterFirstHunkShiftsIndexLines() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-stage-shift-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let git = try GitClient.initializeRepository(at: dir)
        let file = dir.appendingPathComponent("code.txt")
        let base = "a\nb\nc\nd\ne\nf\n"
        try base.write(to: file, atomically: false, encoding: .utf8)
        try git.stage(["code.txt"])
        _ = try ProcessRunner.run("git", ["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-m", "init"], in: dir)

        // Hunk 1 inserts 3 lines near top (shifting line numbers by +3); Hunk 2 inserts a line near bottom.
        let edited = "a\nNEW1\nNEW2\nNEW3\nb\nc\nd\ne\nBOTTOM_NEW\nf\n"
        let headHunks = GitInlineDiff.computeHunks(baseText: base, currentText: edited)
        #expect(headHunks.count == 2)

        // Stage hunk 1 against index.
        let idx0 = try git.fileContent(at: "", path: "code.txt")
        let patch1 = try #require(GitInlineDiff.stagePatchAgainstIndex(
            indexText: idx0, bufferText: edited, targetRange: headHunks[0].newLineRange, path: "code.txt"
        ))
        try git.stagePatch(patch1)

        // Stage hunk 2 against the updated index (whose line numbers shifted by +3!).
        let idx1 = try git.fileContent(at: "", path: "code.txt")
        let patch2 = try #require(GitInlineDiff.stagePatchAgainstIndex(
            indexText: idx1, bufferText: edited, targetRange: headHunks[1].newLineRange, path: "code.txt"
        ))
        try git.stagePatch(patch2)

        let finalIndex = try git.fileContent(at: "", path: "code.txt")
        #expect(finalIndex == edited)
    }

    @Test func parsesGitBlamePorcelainAndRelativeDate() {
        let hash = String(repeating: "a", count: 40)
        let sample = """
        \(hash) 1 1 2
        author Alice
        author-mail <alice@example.com>
        author-time 1700000000
        author-tz +0000
        summary Initial commit
        filename test.swift
        \tlet a = 1
        \(hash) 2 2
        \tlet b = 2
        """
        let map = GitBlameLine.parsePorcelain(sample)
        #expect(map.count == 2)
        #expect(map[0]?.author == "Alice")
        #expect(map[0]?.summary == "Initial commit")
        #expect(map[1]?.author == "Alice")
        #expect(map[0]?.isUncommitted == false)

        let now = Date(timeIntervalSince1970: 1700000000 + 3 * 86_400)
        #expect(GitBlameLine.relativeDate(from: map[0]!.date, to: now) == "3 days ago")
    }

    @Test func gitEditorSettingsDefaultOnAndRoundTrip() throws {
        var settings = EditorSettings()
        #expect(settings.showGitGutterMarkers == true)
        #expect(settings.showInlineGitBlame == true)
        settings.showInlineGitBlame = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.showInlineGitBlame == false)
    }
}
