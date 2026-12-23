@testable import ChillItCore
import Foundation
import Testing

struct AgentWorkspaceTests {
    private func project(_ files: [String: String]) throws -> (AgentWorkspace, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-ws-\(UUID().uuidString)")
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (AgentWorkspace(root: root), root)
    }

    private func text(_ root: URL, _ path: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appendingPathComponent(path)), as: UTF8.self)
    }

    private func snapshot(_ value: JSONValue) -> String { value["snapshot_id"]?.stringValue ?? "" }

    @Test func readsNumberedLinesAndEditsKeepingLineEndings() throws {
        let (ws, root) = try project(["a.txt": "one\r\ntwo\r\nthree\r\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let read = try ws.read(path: "a.txt")
        #expect(read["content"]?.stringValue == "1 | one\n2 | two\n3 | three")
        #expect(read["eol"]?.stringValue == "CRLF")
        let edited = try ws.replaceText(path: "a.txt", snapshotID: snapshot(read), oldText: "two", newText: "TWO\nand a half", expectedCount: 1)
        #expect(try text(root, "a.txt") == "one\r\nTWO\r\nand a half\r\nthree\r\n")
        #expect(edited.change.diff.contains("+TWO"))
        // The returned snapshot chains the next edit without a re-read, also on the inserted lines.
        _ = try ws.replaceText(path: "a.txt", snapshotID: edited.snapshotID, oldText: "and a half", newText: "2.5", expectedCount: 1)
        #expect(try text(root, "a.txt") == "one\r\nTWO\r\n2.5\r\nthree\r\n")
    }

    @Test func refusesStaleAndUnreadEdits() throws {
        let (ws, root) = try project(["a.txt": (1...300).map { "line \($0)" }.joined(separator: "\n") + "\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try ws.read(path: "a.txt", startLine: 1, endLine: 10)
        // Line 250 was not read with this snapshot.
        #expect(throws: AgentToolError.self) {
            try ws.edit(path: "a.txt", snapshotID: snapshot(first), edits: [.init(op: "replace", startLine: 250, content: "x")])
        }
        do {
            _ = try ws.edit(path: "a.txt", snapshotID: snapshot(first), edits: [.init(op: "replace", startLine: 250, content: "x")])
        } catch let error as AgentToolError {
            #expect(error.code == "UNOBSERVED_RANGE")
            #expect(error.recovery?.contains("start_line=250") == true)
        }
        // Someone else changes the file: the old snapshot is stale and names nothing it cannot know.
        try Data("changed\n".utf8).write(to: root.appendingPathComponent("a.txt"))
        do {
            _ = try ws.replaceText(path: "a.txt", snapshotID: snapshot(first), oldText: "line 1", newText: "x", expectedCount: 1)
            Issue.record("expected STALE_SNAPSHOT")
        } catch let error as AgentToolError {
            #expect(error.code == "STALE_SNAPSHOT")
        }
        #expect(try text(root, "a.txt") == "changed\n")
    }

    @Test func explainsMissingAndAmbiguousMatches() throws {
        let (ws, root) = try project(["a.py": "def f():\n    return 1\n\ndef g():\n    return 1\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let id = snapshot(try ws.read(path: "a.py"))
        do {
            _ = try ws.replaceText(path: "a.py", snapshotID: id, oldText: "return 1", newText: "return 2", expectedCount: 1)
            Issue.record("expected MATCH_COUNT_MISMATCH")
        } catch let error as AgentToolError {
            #expect(error.code == "MATCH_COUNT_MISMATCH")
            #expect(error.recovery?.contains("lines 2, 5") == true)
        }
        do {
            _ = try ws.replaceText(path: "a.py", snapshotID: id, oldText: "def f():\nreturn 1", newText: "x", expectedCount: 1)
            Issue.record("expected NO_MATCH")
        } catch let error as AgentToolError {
            #expect(error.code == "NO_MATCH")
            #expect(error.recovery?.contains("Lines 1-2 match when spaces are ignored") == true)
        }
        let both = try ws.replaceText(path: "a.py", snapshotID: id, oldText: "return 1", newText: "return 2", expectedCount: 2)
        #expect(try text(root, "a.py") == "def f():\n    return 2\n\ndef g():\n    return 2\n")
        #expect(!both.snapshotID.isEmpty)
    }

    @Test func writesAppendsMovesDeletesAndUndoes() throws {
        let (ws, root) = try project(["src/a.txt": "a\nb\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        let created = try ws.create(path: "src/new/b.txt", content: "first\n")
        let appended = try ws.append(path: "src/new/b.txt", snapshotID: created.snapshotID, content: "second\n")
        #expect(try text(root, "src/new/b.txt") == "first\nsecond\n")
        let rewritten = try ws.writeFile(path: "src/new/b.txt", snapshotID: appended.snapshotID, content: "whole\nnew\n")
        #expect(try text(root, "src/new/b.txt") == "whole\nnew\n")
        // write_file needs every line read.
        let partial = try ws.read(path: "src/a.txt", startLine: 1, endLine: 1)
        #expect(throws: AgentToolError.self) { try ws.writeFile(path: "src/a.txt", snapshotID: snapshot(partial), content: "x\n") }
        // create never overwrites.
        #expect(throws: AgentToolError.self) { try ws.create(path: "src/a.txt", content: "x") }

        let id = snapshot(try ws.read(path: "src/a.txt"))
        let moved = try ws.move(path: "src/a.txt", snapshotID: id, destination: "src/c.txt")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("src/c.txt").path))
        try ws.undo(moved)
        #expect(try text(root, "src/a.txt") == "a\nb\n")

        let deleted = try ws.delete(path: "src/a.txt", snapshotID: snapshot(try ws.read(path: "src/a.txt")))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("src/a.txt").path))
        try ws.undo(deleted)
        #expect(try text(root, "src/a.txt") == "a\nb\n")

        try ws.undo(rewritten.change)
        #expect(try text(root, "src/new/b.txt") == "first\nsecond\n")
        // Undo refuses when the file moved on since the change.
        try Data("mine\n".utf8).write(to: root.appendingPathComponent("src/new/b.txt"))
        #expect(throws: AgentToolError.self) { try ws.undo(appended.change) }
    }

    @Test func staysInsideTheProject() throws {
        let (ws, root) = try project(["a.txt": "a\n"])
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["../secret.txt", "src/../../x", "C:/Windows/win.ini", "/etc/passwd"] {
            #expect(throws: AgentToolError.self) { try ws.read(path: path) }
        }
        #expect(throws: AgentToolError.self) { try ws.create(path: ".git/config2", content: "x") }
        for path in [".GIT/config", ".git./config", ".git /config", "GIT~1/config", "vendor/lib/.git/config"] {
            #expect(throws: AgentToolError.self, "\(path)") { try ws.create(path: path, content: "x") }
        }
        #expect(try ws.read(path: "./a.txt")["path"]?.stringValue == "a.txt")
        _ = try ws.create(path: ".github/workflows/ci.yml", content: "x")
        _ = try ws.create(path: ".gitignore", content: "x")
    }

    /// A folder link inside the project must not let new files out of it or into `.git`.
    @Test func followsFolderLinksBeforeCreatingFiles() throws {
        let (ws, root) = try project([".git/config": "x", "a.txt": "a\n"])
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("agent-out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { for url in [root, outside] { try? FileManager.default.removeItem(at: url) } }
        for (name, target) in [("out", outside), ("repo", root.appendingPathComponent(".git"))] {
            let link = root.appendingPathComponent(name)
            #if os(Windows)
            // Junctions need no special rights, unlike symbolic links.
            let made = try ProcessRunner.run("cmd", ["/c", "mklink", "/J", link.path.windowsPath, target.path.windowsPath])
            #expect(made.succeeded)
            #else
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            #endif
            #expect(throws: AgentToolError.self) { try ws.create(path: name + "/new/file.txt", content: "x") }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test func showsBigFilesInPartsWithWhereToContinue() throws {
        let (ws, root) = try project(["big.txt": (1...1000).map { "line \($0)" }.joined(separator: "\n")])
        defer { try? FileManager.default.removeItem(at: root) }
        let read = try ws.read(path: "big.txt")
        #expect(read["shown_lines"]?.stringValue == "1-200")
        #expect(read["next_start_line"]?.intValue == 201)
        #expect(read["total_lines"]?.intValue == 1000)
    }
}

#if os(Windows)
private extension String {
    /// `C:\a\b` for `C:/a/b` or `/C:/a/b`, as `mklink` wants it.
    var windowsPath: String { (hasPrefix("/") ? String(dropFirst()) : self).replacingOccurrences(of: "/", with: "\\") }
}
#endif
