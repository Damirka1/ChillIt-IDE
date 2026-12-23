@testable import ChillItCore
import Foundation
import Testing

@Suite(.enabled(if: ProcessRunner.locate("git") != nil))
struct GitConflictTests {
    /// `main` and `side` both changed a.txt (twice on side) and pic.bin; main deleted gone.txt, side edited it.
    private func makeRepository() throws -> GitClient {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("conflict-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let git = GitClient(root: root)
        try git.git(["init", "-q", "-b", "main"])
        for (key, value) in ["user.name": "ChillIt Tests", "user.email": "tests@example.invalid", "commit.gpgsign": "false",
                             "core.autocrlf": "false", "merge.conflictStyle": "merge"] { try git.git(["config", key, value]) }
        try write(git, "a.txt", "base\n")
        try git.commit(message: "base", paths: ["a.txt"])
        try git.createBranch("side")
        try write(git, "a.txt", "side\n")
        try git.commit(message: "side one", paths: ["a.txt"])
        try write(git, "a.txt", "side two\n")
        try git.commit(message: "side two", paths: ["a.txt"])
        try git.checkout("main")
        try write(git, "a.txt", "main\n")
        try git.commit(message: "main", paths: ["a.txt"])
        return git
    }

    private func write(_ git: GitClient, _ name: String, _ text: String) throws {
        try FileIOGate.write(Data(text.utf8), to: git.root.appendingPathComponent(name))
    }

    private func read(_ git: GitClient, _ name: String) -> String? {
        (try? FileIOGate.read(git.root.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func continuesARebaseFromConflictToConflict() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        try git.checkout("side")
        #expect(git.operation() == nil)
        #expect(throws: GitError.self) { try git.continueOperation() }
        #expect(throws: GitError.self) { try git.git(["rebase", "main"]) }
        #expect(git.operation() == GitOperation(kind: .rebase, step: 1, total: 2))
        #expect(try git.snapshot().operation?.kind == .rebase)
        #expect(throws: GitError.self) { try git.continueOperation() }
        #expect(throws: GitError.self) { try git.markResolved("a.txt") }

        // Edited by hand, not staged; the next commit conflicts again.
        try write(git, "a.txt", "main and side\n")
        #expect(try git.continueOperation() == GitOperation(kind: .rebase, step: 2, total: 2))
        #expect(try git.status().map(\.kind) == [.conflicted])

        // In a rebase the user's own commits are Git's "theirs".
        try git.resolveConflict("a.txt", keeping: .mine)
        #expect(read(git, "a.txt") == "side two\n")
        #expect(try git.continueOperation() == nil)
        #expect(git.operation() == nil)
        #expect(try git.currentBranch() == "side")
        #expect(try git.history().commits.map(\.subject) == ["side two", "side one", "main", "base"])
    }

    @Test func skipsAndAbortsARebase() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        try git.checkout("side")
        let before = git.headCommitHash()
        #expect(throws: GitError.self) { try git.git(["rebase", "main"]) }
        #expect(try git.skipCommit() == GitOperation(kind: .rebase, step: 2, total: 2))
        try git.abortOperation()
        #expect(git.operation() == nil && git.headCommitHash() == before)
        #expect(read(git, "a.txt") == "side two\n")

        // A commit that ends up with nothing new is left out.
        #expect(throws: GitError.self) { try git.git(["rebase", "main"]) }
        try git.resolveConflict("a.txt", keeping: .theirs)
        #expect(read(git, "a.txt") == "main\n")
        #expect(try git.continueOperation()?.step == 2)
        try git.resolveConflict("a.txt", keeping: .theirs)
        #expect(try git.continueOperation() == nil)
        #expect(try git.history().commits.map(\.subject) == ["main", "base"])
    }

    @Test func finishesAMergeWithItsOwnMessage() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        #expect(throws: GitError.self) { try git.git(["merge", "side"]) }
        #expect(git.operation() == GitOperation(kind: .merge))
        #expect(throws: GitError.self) { try git.skipCommit() }
        try git.resolveConflict("a.txt", keeping: .mine)
        #expect(read(git, "a.txt") == "main\n")
        #expect(try git.continueOperation() == nil)
        let commit = try #require(git.history().commits.first)
        #expect(commit.parents.count == 2 && commit.subject == "Merge branch 'side'")
        #expect(!commit.message.contains("Conflicts"))
    }

    /// Git cannot put markers into these, so they look finished but are not.
    @Test func waitsForADecisionAboutFilesWithoutMarkers() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        try git.git(["reset", "-q", "--hard", "HEAD~1"])
        try write(git, "pic.bin", "\0base")
        try write(git, "gone.txt", "base\n")
        try git.commit(message: "files", paths: ["pic.bin", "gone.txt"])
        try git.createBranch("other")
        try write(git, "pic.bin", "\0other")
        try write(git, "gone.txt", "other\n")
        try git.commit(message: "other", paths: ["pic.bin", "gone.txt"])
        try git.checkout("main")
        try write(git, "pic.bin", "\0main")
        try FileManager.default.removeItem(at: git.root.appendingPathComponent("gone.txt"))
        try git.commit(message: "main", paths: ["pic.bin", "gone.txt"])
        #expect(throws: GitError.self) { try git.git(["cherry-pick", "other"]) }
        #expect(git.operation()?.kind == .cherryPick)
        #expect(throws: GitError(message: L("Resolve the conflicts first: \("gone.txt, pic.bin")"))) { try git.continueOperation() }
        try git.resolveConflict("gone.txt", keeping: .mine)
        #expect(read(git, "gone.txt") == nil)
        try git.resolveConflict("pic.bin", keeping: .theirs)
        #expect(read(git, "pic.bin") == "\0other")
        #expect(try git.continueOperation() == nil)
        #expect(try git.status().isEmpty)
    }

    @Test func findsAndResolvesMarkedBlocks() throws {
        let text = """
        top
        <<<<<<< HEAD
        ours
        ||||||| base
        old
        =======
        theirs
        more
        >>>>>>> side
        =======
        <<<<<<< HEAD
        =======
        added
        >>>>>>> side
        <<<<<<< unfinished
        end
        """
        let lines = text.components(separatedBy: "\n")
        let blocks = ConflictBlock.find(in: lines)
        #expect(blocks.map(\.lines) == [1...8, 10...13])
        let first = try #require(blocks.first), last = try #require(blocks.last)
        #expect(first.oursLabel == "HEAD" && first.theirsLabel == "side")
        #expect(first.resolved(.ours, in: lines).prefix(3) == ["top", "ours", "======="])
        #expect(first.resolved(.both, in: lines).prefix(5) == ["top", "ours", "theirs", "more", "======="])
        #expect(last.ours.isEmpty)
        #expect(last.resolved(.ours, in: lines).suffix(3) == ["=======", "<<<<<<< unfinished", "end"])
        #expect(ConflictBlock.find(in: first.resolved(.theirs, in: lines)).count == 1)
    }
}
