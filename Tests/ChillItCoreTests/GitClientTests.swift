@testable import ChillItCore
import Foundation
import Testing

struct GitClientTests {
    @Test
    func parsesPorcelainStatus() {
        let raw = " M Sources/a.swift\0A  new.swift\0R  renamed.swift\0old.swift\0?? notes.md\0UU merge.swift\0 D gone.swift\0"
        let status = GitClient.parseStatus(raw)
        #expect(status == [
            GitFileStatus(path: "gone.swift", kind: .deleted, isStaged: false),
            GitFileStatus(path: "merge.swift", kind: .conflicted, isStaged: false),
            GitFileStatus(path: "new.swift", kind: .added, isStaged: true),
            GitFileStatus(path: "notes.md", kind: .untracked, isStaged: false),
            GitFileStatus(path: "renamed.swift", kind: .renamed, isStaged: true),
            GitFileStatus(path: "Sources/a.swift", kind: .modified, isStaged: false)
        ])
    }

    private func makeRepository() throws -> GitClient {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("git-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let client = GitClient(root: root)
        try client.git(["init", "-q", "-b", "main"])
        try client.git(["config", "user.name", "ChillIt Tests"])
        try client.git(["config", "user.email", "tests@example.invalid"])
        try client.git(["config", "commit.gpgsign", "false"])
        return client
    }

    @Test(.enabled(if: ProcessRunner.locate("git") != nil))
    func commitsSelectedFilesAndSwitchesBranches() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        try FileIOGate.write(Data("one\n".utf8), to: git.root.appendingPathComponent("a.txt"))
        try FileIOGate.write(Data("two\n".utf8), to: git.root.appendingPathComponent("b.txt"))
        #expect(try git.status().map(\.kind) == [.untracked, .untracked])
        #expect(try git.diff("a.txt").contains("+one"))

        try git.commit(message: "feat: add a", paths: ["a.txt"])
        #expect(try git.status() == [GitFileStatus(path: "b.txt", kind: .untracked, isStaged: false)])

        try FileIOGate.write(Data("one\nmore\n".utf8), to: git.root.appendingPathComponent("a.txt"))
        #expect(try git.status().first == GitFileStatus(path: "a.txt", kind: .modified, isStaged: false))
        #expect(try git.diff("a.txt").contains("+more"))

        #expect(try git.currentBranch() == "main")
        try git.createBranch("feature/x")
        #expect(try git.currentBranch() == "feature/x")
        #expect(try git.localBranches().sorted() == ["feature/x", "main"])
        try git.checkout("main")
        #expect(try git.currentBranch() == "main")

        #expect(throws: GitError.self) { try git.commit(message: "  ", paths: ["b.txt"]) }
        #expect(GitClient.repository(containing: git.root)?.root.lastPathComponent == git.root.lastPathComponent)
    }

    @Test(.enabled(if: ProcessRunner.locate("git") != nil))
    func readsAndFiltersPagedHistory() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        #expect(try git.history().commits.isEmpty)
        #expect(try git.historyBranches().isEmpty)

        try git.git(["commit", "--allow-empty", "-m", "Initial commit", "-m", "Find [Search] in the body."])
        let initial = try #require(git.history().commits.first)
        try git.git(["-c", "tag.gpgSign=false", "tag", "release/1", initial.hash])
        try git.git(["-c", "tag.gpgSign=false", "tag", "main", initial.hash])
        try git.git(["commit", "--allow-empty", "-m", "Main change"])
        try git.git(["checkout", "-b", "feature/log", initial.hash, "--"])
        try git.git(["commit", "--allow-empty", "-m", "Feature [search]"])
        let feature = try #require(git.history(branch: "refs/heads/feature/log").commits.first)
        try git.git(["update-ref", "refs/remotes/origin/log", feature.hash])
        try git.git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/log"])

        #expect(try git.historyBranches() == ["refs/heads/feature/log", "refs/heads/main", "refs/remotes/origin/log"])
        #expect(try git.history(branch: "refs/heads/main").commits.map(\.subject) == ["Main change", "Initial commit"])
        #expect(try git.history(branch: "refs/remotes/origin/log").commits.map(\.hash) == [feature.hash, initial.hash])

        let first = try git.history(search: "[SEARCH]", limit: 1)
        #expect(first.hasMore)
        #expect(first.commits.map(\.hash) == [feature.hash])
        let second = try git.history(search: "[SEARCH]", offset: 1, limit: 1)
        #expect(!second.hasMore)
        let commit = try #require(second.commits.first)
        #expect(commit.hash == initial.hash)
        #expect(commit.parents.isEmpty)
        #expect(feature.parents == [initial.hash])
        #expect(commit.author == "ChillIt Tests")
        #expect(commit.refs.contains("tag: release/1"))
        #expect(commit.message == "Initial commit\n\nFind [Search] in the body.\n")
        let timestamp = try git.git(["show", "-s", "--format=%at", commit.hash])
        #expect(commit.date.timeIntervalSince1970 == TimeInterval(timestamp.trimmingCharacters(in: .newlines)))
        #expect(try git.history(search: "--not-a-git-option").commits.isEmpty)

        try git.git(["checkout", "--detach", initial.hash])
        try git.git(["commit", "--allow-empty", "-m", "Detached commit"])
        #expect(try git.history().commits.contains { $0.subject == "Detached commit" && $0.refs.contains("HEAD") })
    }

    @Test(.enabled(if: ProcessRunner.locate("git") != nil))
    func readsRootChangesAndLiteralFileDiffs() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        let oldName = "old [draft].txt"
        let newName = "new [draft].txt"
        let other = "other.txt"
        try FileIOGate.write(Data("first\n".utf8), to: git.root.appendingPathComponent(oldName))
        try FileIOGate.write(Data("before\n".utf8), to: git.root.appendingPathComponent(other))
        try git.git(["add", "--all"])
        try git.git(["commit", "-m", "Root commit"])
        let initial = try #require(git.history().commits.first)
        let rootFiles = try git.commitFiles(initial)
        #expect(Set(rootFiles.map(\.path)) == [oldName, other])
        #expect(rootFiles.allSatisfy { $0.status == "A" })
        let original = try #require(rootFiles.first { $0.path == oldName })
        #expect(try git.commitDiff(initial, file: original).contains("+first"))

        try git.git(["mv", "--", oldName, newName])
        try FileIOGate.write(Data("after\n".utf8), to: git.root.appendingPathComponent(other))
        try git.git(["commit", "-am", "Rename and edit"])
        let commit = try #require(git.history().commits.first)
        let files = try git.commitFiles(commit)
        let rename = try #require(files.first { $0.path == newName })
        #expect(rename == GitCommitFile(status: "R100", path: newName, oldPath: oldName))
        #expect(files.contains(GitCommitFile(status: "M", path: other, oldPath: nil)))
        let patch = try git.commitDiff(commit, file: rename)
        #expect(patch.contains("rename from \(oldName)"))
        #expect(patch.contains("rename to \(newName)"))
        #expect(!patch.contains(other))
        #expect(try git.commitDiff(commit).contains("+after"))
    }

    @Test(.enabled(if: ProcessRunner.locate("git") != nil))
    func readsMergeAgainstFirstParent() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        try git.git(["commit", "--allow-empty", "-m", "Initial"])
        try git.createBranch("feature")
        try FileIOGate.write(Data("feature\n".utf8), to: git.root.appendingPathComponent("feature.txt"))
        try git.commit(message: "Feature file", paths: ["feature.txt"])
        try git.checkout("main")
        try FileIOGate.write(Data("main\n".utf8), to: git.root.appendingPathComponent("main.txt"))
        try git.commit(message: "Main file", paths: ["main.txt"])
        try git.git(["merge", "--no-ff", "-m", "Merge feature", "feature"])

        let merge = try #require(git.history().commits.first)
        #expect(merge.subject == "Merge feature")
        let parents = try ["refs/heads/main^", "refs/heads/feature"].map {
            try git.git(["rev-parse", $0]).trimmingCharacters(in: .newlines)
        }
        #expect(merge.parents == parents)
        #expect(try git.commitFiles(merge).map(\.path) == ["feature.txt"])
        let patch = try git.commitDiff(merge)
        #expect(patch.contains("+feature"))
        #expect(!patch.contains("main.txt"))
    }
}
