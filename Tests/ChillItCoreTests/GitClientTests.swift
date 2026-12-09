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
}
