@testable import ChillItCore
import Foundation
import Testing

/// From the agent's copy to a pull request, with a folder in place of GitHub and a script in place of `gh`.
@Suite(.serialized) struct GitCopyRequestTests {
    private let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("requests-\(UUID())", isDirectory: true)

    private func write(_ text: String, _ name: String, _ root: URL) throws {
        let file = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileIOGate.write(Data(text.utf8), to: file)
    }

    /// A project on `dev` with a server that has all of it.
    private func project() throws -> GitClient {
        let root = base.appendingPathComponent("shop", isDirectory: true), server = base.appendingPathComponent("server.git", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let git = GitClient(root: root)
        _ = try git.git(["init", "-q"])
        for (key, value) in [("user.name", "Ann"), ("user.email", "ann@example.com"), ("commit.gpgsign", "false"), ("core.autocrlf", "false")] { _ = try git.git(["config", key, value]) }
        _ = try git.git(["checkout", "-q", "-b", "dev"])
        try write("one\n", "a.txt", root)
        try commit("first", git)
        _ = try git.git(["init", "-q", "--bare", WorkspacePaths.display(server)])
        _ = try git.git(["remote", "add", "origin", WorkspacePaths.display(server)])
        _ = try git.git(["push", "-q", "origin", "dev"])
        return git
    }

    private func commit(_ message: String, _ git: GitClient) throws {
        _ = try git.git(["add", "-A"])
        _ = try git.git(["commit", "-qm", message])
    }

    @Test func takesWorkOfATaskToAPullRequest() throws {
        defer { GitHubCLI.tool = "gh"; try? FileManager.default.removeItem(at: base) }
        let git = try project(), id = UUID()
        try write("mine\n", "b.txt", git.root)
        try commit("not pushed", git)
        var copy = try git.makeCopy(for: id, in: GitCopy.folder(of: id, in: base), branch: "feature/7-two", task: 7)
        #expect(copy.branch == "feature/7-two" && copy.origin == "dev" && copy.task == 7)
        #expect(throws: GitCopyError.self, "the branch is taken") { _ = try git.makeCopy(for: UUID(), in: base.appendingPathComponent("x"), branch: "feature/7-two") }
        #expect(throws: GitCopyError.self, "nothing changed yet") { _ = try GitClient.proposal(of: copy) }

        try write("two\n", "a.txt", copy.url)
        try write("cache", "shop/__pycache__/a.pyc", copy.url)
        // The agent was told not to, but it made a commit.
        let source = GitClient(root: copy.url)
        _ = try source.git(["-c", "user.name=Agent", "commit", "-qam", "wip"])
        try write("new\n", "shop/c.txt", copy.url)
        let proposal = try GitClient.proposal(of: copy)
        #expect(proposal.files.map(\.path) == ["a.txt", "shop/c.txt"])
        #expect(proposal.target == "dev" && proposal.unpushed == 1 && !proposal.isPublished)

        // `gh` is not there: the branch is on the server already, and the next attempt goes on from there.
        GitHubCLI.tool = "no-such-gh"
        #expect(throws: (any Error).self) { _ = try GitClient.publish(&copy, title: "Two", body: "", isDraft: false, into: "dev") }
        #expect(copy.request == nil)
        GitHubCLI.tool = try fakeGH()
        #expect(try GitClient.publish(&copy, title: "Two", body: "OP#7", isDraft: true, into: "dev") == "https://github.com/x/shop/pull/5")
        let log = try source.git(["log", "--format=%an: %s", "origin/dev..origin/feature/7-two"]).split(separator: "\n")
        #expect(log == ["Ann: Two (#7)", "Ann: not pushed"], "one commit of the user, whatever the agent did")
        #expect(try GitClient.proposal(of: copy).isPublished)
        let call = String(decoding: try FileIOGate.read(base.appendingPathComponent("call.txt")), as: UTF8.self)
        for part in ["--head", "feature/7-two", "--title=Two", "--base=dev", "--draft"] { #expect(call.contains(part), "\(part)") }

        // After a review: another commit, no second pull request.
        try write("three\n", "a.txt", copy.url)
        #expect(try !GitClient.proposal(of: copy).isPublished)
        try FileManager.default.removeItem(at: base.appendingPathComponent("call.txt"))
        _ = try GitClient.publish(&copy, title: "Three", body: "", isDraft: false, into: "dev")
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("call.txt").path))
        #expect(try source.git(["log", "-1", "--format=%s", "origin/feature/7-two"]).hasPrefix("Three"))
        // The project itself has seen nothing of it, and can still take it.
        #expect(try String(decoding: FileIOGate.read(git.root.appendingPathComponent("a.txt")), as: UTF8.self) == "one\n")
        #expect(try GitClient.bring(&copy) == ["a.txt", "shop/c.txt"])
        #expect(try JSONDecoder().decode(GitCopy.self, from: JSONEncoder().encode(copy)) == copy)
    }

    /// Writes down how it was called and answers as `gh pr create` does.
    private func fakeGH() throws -> String {
        let call = WorkspacePaths.display(base.appendingPathComponent("call.txt"))
        #if os(Windows)
        let file = base.appendingPathComponent("gh.cmd")
        try write("@echo off\r\necho %* > \"\(call.replacingOccurrences(of: "/", with: "\\"))\"\r\necho https://github.com/x/shop/pull/5\r\n", "gh.cmd", base)
        #else
        let file = base.appendingPathComponent("gh")
        try write("#!/bin/sh\necho \"$@\" > '\(call)'\necho https://github.com/x/shop/pull/5\n", "gh", base)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        #endif
        return WorkspacePaths.display(file)
    }

    @Test func readsCopiesOfOlderVersions() throws {
        let old = #"{"project":"/p","path":"/c","branch":"chillit/1","base":"abc"}"#
        let copy = try JSONDecoder().decode(GitCopy.self, from: Data(old.utf8))
        #expect(copy.start == nil && copy.task == nil && copy.request == nil)
    }

    @Test func saysHowTheChangesWereTested() throws {
        #expect(AgentCheck(["passed": 0, "failed": 0]) == nil)
        var check = try #require(AgentCheck(["passed": 4, "failed": 0]))
        #expect(check.isGood && check.summary == "Tests passed: 4")
        check.isOutdated = true
        #expect(!check.isGood && check.summary.contains("changed after"))
        #expect(AgentCheck(["passed": 1, "failed": 0, "filter": "cart"])?.summary.contains("not all") == true)
        #expect(AgentCheck(["passed": 0, "failed": 0, "error": "no build"])?.isGood == false)
        #expect(TaskAssignment.requestBody(" Done. \n", task: 7) == "Done.\n\nOP#7")
        #expect(TaskAssignment.requestBody("", task: nil).isEmpty)
    }
}
