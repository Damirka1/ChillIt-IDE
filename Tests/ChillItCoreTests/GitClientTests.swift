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
            GitFileStatus(path: "renamed.swift", kind: .renamed, isStaged: true, originalPath: "old.swift"),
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
    func stagesRollsBackIgnoresAndFiltersHistoryByFile() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        let a = git.root.appendingPathComponent("a.txt")
        try FileIOGate.write(Data("one\n".utf8), to: a)
        try FileIOGate.write(Data("x\n".utf8), to: git.root.appendingPathComponent("b.txt"))
        try git.commit(message: "feat: add a and b", paths: ["a.txt", "b.txt"])
        try FileIOGate.write(Data("x\ny\n".utf8), to: git.root.appendingPathComponent("b.txt"))
        try git.commit(message: "feat: change b", paths: ["b.txt"])

        // History of one file skips commits that did not touch it.
        #expect(try git.history(path: "a.txt").commits.map(\.subject) == ["feat: add a and b"])
        #expect(try git.history(path: "b.txt").commits.count == 2)

        try FileIOGate.write(Data("changed\n".utf8), to: a)
        try git.stage(["a.txt"])
        #expect(try git.status().first?.isStaged == true)
        try git.unstage(["a.txt"])
        #expect(try git.status().first == GitFileStatus(path: "a.txt", kind: .modified, isStaged: false))
        try git.rollback(["a.txt"])
        #expect(try git.status().isEmpty)
        // core.autocrlf may check it out with CRLF on Windows.
        #expect(try String(contentsOf: a, encoding: .utf8).trimmingCharacters(in: .newlines) == "one")

        try FileIOGate.write(Data("log\n".utf8), to: git.root.appendingPathComponent("debug.log"))
        #expect(try git.addToGitignore("*.log"))
        #expect(try git.addToGitignore("*.log") == false)
        #expect(try git.status() == [GitFileStatus(path: ".gitignore", kind: .untracked, isStaged: false)])
    }

    /// Next.js names files `[id].tsx`; as a pattern that is also `i.tsx`.
    @Test(.enabled(if: ProcessRunner.locate("git") != nil))
    func takesPathsLiterally() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        for name in ["[id].tsx", "i.tsx"] { try FileIOGate.write(Data("one\n".utf8), to: git.root.appendingPathComponent(name)) }
        try git.commit(message: "feat: add", paths: ["[id].tsx", "i.tsx"])
        for name in ["[id].tsx", "i.tsx"] { try FileIOGate.write(Data("two\n".utf8), to: git.root.appendingPathComponent(name)) }
        try git.stage(["[id].tsx"])
        #expect(try git.status().filter(\.isStaged).map(\.path) == ["[id].tsx"])
        try git.rollback(["[id].tsx"])
        #expect(try git.status().map(\.path) == ["i.tsx"])
    }

    @Test(.enabled(if: ProcessRunner.locate("git") != nil))
    func namesTheBranchBeforeTheFirstCommit() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        #expect(try git.currentBranch() == "main")
        try git.git(["commit", "--allow-empty", "-m", "first"])
        try git.git(["checkout", "-q", "--detach"])
        #expect(try git.currentBranch() == git.headCommitHash()?.prefix(git.currentBranch().count).description)
    }

    @Test(.enabled(if: ProcessRunner.locate("git") != nil))
    func commitsAMergeOnceItsConflictsAreResolved() throws {
        let git = try makeRepository()
        defer { try? FileManager.default.removeItem(at: git.root) }
        func write(_ name: String, _ text: String) throws { try FileIOGate.write(Data(text.utf8), to: git.root.appendingPathComponent(name)) }
        try write("a.txt", "base\n")
        try git.commit(message: "base", paths: ["a.txt"])
        try git.createBranch("side")
        try write("a.txt", "side\n")
        try write("b.txt", "side\n")
        try git.commit(message: "side", paths: ["a.txt", "b.txt"])
        try git.checkout("main")
        try write("a.txt", "main\n")
        try git.commit(message: "main", paths: ["a.txt"])
        #expect(throws: GitError.self) { try git.git(["merge", "side"]) }

        #expect(throws: GitError.self) { try git.commit(message: "merge", paths: ["a.txt"]) }
        #expect(try git.status().contains { $0.kind == .conflicted })
        try write("a.txt", "both\n")
        try git.commit(message: "merge", paths: ["a.txt"])
        #expect(try git.status().isEmpty)
        #expect(try git.history().commits.first?.parents.count == 2)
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

    @Test(.enabled(if: ProcessRunner.locate("git") != nil))
    func fetchesPullsPushesAndTracksAheadBehind() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("git-remote-" + UUID().uuidString)
        let bare = base.appendingPathComponent("origin.git")
        let localA = base.appendingPathComponent("repoA")
        let localB = base.appendingPathComponent("repoB")
        let fm = FileManager.default
        try fm.createDirectory(at: bare, withIntermediateDirectories: true)
        try fm.createDirectory(at: localA, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        #expect(try ProcessRunner.run("git", ["init", "--bare", "-b", "main"], in: bare).succeeded)
        #expect(try ProcessRunner.run("git", ["init", "-b", "main"], in: localA).succeeded)
        let clientA = GitClient(root: localA)
        try clientA.git(["config", "user.name", "ChillIt Test"])
        try clientA.git(["config", "user.email", "test@chillit.dev"])
        try clientA.git(["remote", "add", "origin", bare.path])

        // Initial commit and first push automatically sets upstream (-u origin main).
        try FileIOGate.write(Data("v1\n".utf8), to: localA.appendingPathComponent("a.txt"))
        try clientA.commitAndPush(message: "Initial", paths: ["a.txt"])
        let trackingAfterFirstPush = clientA.aheadBehind()
        #expect(trackingAfterFirstPush.upstream == "origin/main")
        #expect(trackingAfterFirstPush.ahead == 0)
        #expect(trackingAfterFirstPush.behind == 0)

        // Clone into repoB and push a new commit.
        #expect(try ProcessRunner.run("git", ["clone", bare.path, localB.path], in: base).succeeded)
        let clientB = GitClient(root: localB)
        try clientB.git(["config", "user.name", "ChillIt Test"])
        try clientB.git(["config", "user.email", "test@chillit.dev"])
        try FileIOGate.write(Data("from B\n".utf8), to: localB.appendingPathComponent("b.txt"))
        try clientB.commitAndPush(message: "From B", paths: ["b.txt"])

        // Fetch in repoA shows behind == 1, then ff-only pull updates cleanly.
        try clientA.fetch()
        #expect(clientA.aheadBehind().behind == 1)
        #expect(clientA.aheadBehind().ahead == 0)
        #expect(try clientA.pull(strategy: .fastForwardOnly) == .updated)
        #expect(clientA.aheadBehind().behind == 0)
        #expect(fm.fileExists(atPath: localA.appendingPathComponent("b.txt").path))

        // Diverge repoA and repoB: ff-only reports .diverged, rebase resolves it cleanly.
        try FileIOGate.write(Data("from A\n".utf8), to: localA.appendingPathComponent("onlyA.txt"))
        try clientA.commit(message: "Only A", paths: ["onlyA.txt"])
        #expect(clientA.aheadBehind().ahead == 1)

        try FileIOGate.write(Data("from B2\n".utf8), to: localB.appendingPathComponent("onlyB.txt"))
        try clientB.commitAndPush(message: "Only B", paths: ["onlyB.txt"])

        let outcome = try clientA.pull(strategy: .fastForwardOnly)
        if case .diverged = outcome {
            // Expected when histories diverge.
        } else {
            Issue.record("Expected .diverged from ff-only pull, got \(outcome)")
        }

        #expect(try clientA.pull(strategy: .rebase) == .updated)
        #expect(clientA.aheadBehind().ahead == 1)
        #expect(clientA.aheadBehind().behind == 0)
        try clientA.push()
        #expect(clientA.aheadBehind().ahead == 0)
    }

    @Test(.enabled(if: ProcessRunner.locate("git") != nil))
    func initializesRepositoryWithMasterBranch() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("git-init-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(GitClient.repository(containing: folder) == nil)
        let client = try GitClient.initializeRepository(at: folder)
        #expect(GitClient.repository(containing: folder) != nil)
        let head = try client.git(["symbolic-ref", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(head == "master")
    }
}
