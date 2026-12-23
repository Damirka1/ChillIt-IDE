@testable import ChillItCore
import Foundation
import Testing

@Suite(.enabled(if: ProcessRunner.locate("git") != nil))
struct GitRewritingTests {
    private func makeRepository() throws -> GitClient {
        // The quote and the space go through Git's shell.
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("it's a repo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let git = GitClient(root: root)
        try git.git(["init", "-q", "-b", "main"])
        for (key, value) in ["user.name": "ChillIt Tests", "user.email": "tests@example.invalid", "commit.gpgsign": "false",
                             "core.autocrlf": "false"] { try git.git(["config", key, value]) }
        for name in ["one", "two", "three", "four"] {
            try write(git, name + ".txt", name + "\n")
            try git.commit(message: name + "\n\nabout " + name, paths: [name + ".txt"])
        }
        return git
    }

    private func write(_ git: GitClient, _ name: String, _ text: String) throws {
        try FileIOGate.write(Data(text.utf8), to: git.root.appendingPathComponent(name))
    }
    private func read(_ git: GitClient, _ name: String) -> String? {
        (try? FileIOGate.read(git.root.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) }
    }
    private func subjects(_ git: GitClient) throws -> [String] { try git.history().commits.map(\.subject) }

    @Test func amendAddsFilesOrOnlyTheMessage() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        try write(git, "four.txt", "4\n")
        try write(git, "other.txt", "stays\n")
        try git.amend(message: "four again", paths: ["four.txt"])
        #expect(try git.lastMessage() == "four again" && subjects(git).count == 4)
        #expect(try git.status().map(\.path) == ["other.txt"])
        try git.amend(message: "only words", paths: [])
        #expect(try git.lastMessage() == "only words" && git.status().map(\.path) == ["other.txt"])
        #expect(!git.isPushed())
    }

    @Test func stashKeepsNewFilesAndTellsAboutConflicts() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        try write(git, "one.txt", "changed\n")
        try write(git, "new.txt", "new\n")
        try git.stash(message: "later", paths: ["one.txt", "new.txt"])
        #expect(try git.status().isEmpty && read(git, "new.txt") == nil)
        try write(git, "two.txt", "x\n")
        try git.stash(message: "", paths: ["two.txt"])
        let stashes = try git.stashes()
        #expect(stashes.count == 2 && stashes[1].message.hasSuffix("later"))
        try git.drop(stashes[0])
        // The number of this one is another now.
        #expect(try git.apply(stashes[1], dropping: true) == false)
        #expect(read(git, "one.txt") == "changed\n" && read(git, "new.txt") == "new\n")
        #expect(try git.stashes().isEmpty)
        #expect(throws: GitError.self) { try git.apply(stashes[1], dropping: false) }

        try git.stash(message: "mine", paths: ["one.txt"])
        try write(git, "one.txt", "other\n")
        try git.commit(message: "other", paths: ["one.txt"])
        #expect(try git.apply(git.stashes()[0], dropping: true) == true)
        #expect(try git.stashes().count == 1)
    }

    @Test func cherryPickAndRevert() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        let four = try git.history().commits[0]
        #expect(try git.revert(four) == nil)
        #expect(read(git, "four.txt") == nil)
        #expect(try git.cherryPick(four) == nil)
        #expect(read(git, "four.txt") == "four\n")
        #expect(try subjects(git).prefix(2) == ["four", "Revert \"four\""])
        // It is there already: an error, and nothing is left half done.
        #expect(throws: GitError.self) { try git.cherryPick(four) }
        #expect(git.operation() == nil)
        try write(git, "four.txt", "mine\n")
        try git.commit(message: "mine", paths: ["four.txt"])
        #expect(try git.revert(four)?.kind == .revert)
    }

    @Test func rebaseReordersJoinsRenamesAndDrops() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        let first = try git.history().commits[2]
        var steps = try git.rebaseSteps(from: first)
        #expect(steps.map(\.commit.subject) == ["two", "three", "four"])
        try write(git, "one.txt", "not committed\n")
        steps = [GitRebaseStep(steps[2].commit, message: "fourth: \"new\" $name"), GitRebaseStep(steps[0].commit, action: .squash),
                 GitRebaseStep(steps[1].commit, action: .drop)]
        #expect(try git.rebase(steps, from: first) == nil)
        #expect(try subjects(git) == ["fourth: \"new\" $name", "one"])
        #expect(try git.lastMessage() == "fourth: \"new\" $name\n\ntwo\n\nabout two")
        #expect(read(git, "two.txt") == "two\n" && read(git, "three.txt") == nil && read(git, "one.txt") == "not committed\n")

        // From the very first commit, its message kept.
        let root = try #require(try git.history().commits.last)
        let all = try git.rebaseSteps(from: root)
        #expect(try git.rebase([all[0], GitRebaseStep(all[1].commit, action: .fixup)], from: root) == nil)
        #expect(try git.lastMessage() == "one\n\nabout one" && subjects(git).count == 1)
        #expect(GitRebaseStep.problem([GitRebaseStep(root, action: .fixup)]) != nil)
    }

    @Test func aSkippedCommitTakesItsNewMessageWithIt() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        for text in ["a\n", "b\n"] {
            try write(git, "same.txt", text)
            try git.commit(message: "same " + text, paths: ["same.txt"])
        }
        let first = try git.history().commits[1]
        let steps = try git.rebaseSteps(from: first)
        let stopped = try git.rebase([GitRebaseStep(steps[1].commit, message: "renamed"), steps[0]], from: first)
        #expect(stopped?.kind == .rebase)
        _ = try git.skipCommit()
        #expect(git.operation() == nil)
        #expect(try subjects(git) == ["same a", "four", "three", "two", "one"])
    }
}
