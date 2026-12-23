@testable import ChillItCore
import Foundation
import Testing

struct GitCopyTests {
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent("copies-\(UUID())", isDirectory: true)

    private func repository() throws -> GitClient {
        let root = base.appendingPathComponent("shop", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let git = GitClient(root: root)
        _ = try git.git(["init", "-q"])
        for (key, value) in [("user.name", "T"), ("user.email", "t@t"), ("commit.gpgsign", "false"), ("core.autocrlf", "false")] { _ = try git.git(["config", key, value]) }
        try write("one\ntwo\nthree\n", "a.txt", root)
        _ = try git.git(["add", "-A"])
        _ = try git.git(["commit", "-qm", "first"])
        return git
    }

    private func write(_ text: String, _ name: String, _ root: URL) throws { try FileIOGate.write(Data(text.utf8), to: root.appendingPathComponent(name)) }
    private func read(_ name: String, _ root: URL) throws -> String { String(decoding: try FileIOGate.read(root.appendingPathComponent(name)), as: UTF8.self) }

    @Test func bringsChangesTwiceAndKeepsWhatWasNotTaken() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let git = try repository(), id = UUID()
        var copy = try git.makeCopy(for: id, in: GitCopy.folder(of: id, in: base))
        #expect(try GitClient.bring(&copy).isEmpty)

        try write("ONE\ntwo\nthree\n", "a.txt", copy.url)
        try write("new\n", "имя.txt", copy.url)
        #expect(try read("a.txt", git.root) == "one\ntwo\nthree\n")
        #expect(try Set(GitClient.bring(&copy)) == ["a.txt", "имя.txt"])
        #expect(try read("a.txt", git.root) == "ONE\ntwo\nthree\n" && read("имя.txt", git.root) == "new\n")

        // Only what is new comes the second time.
        try write("ONE\ntwo\nTHREE\n", "a.txt", copy.url)
        #expect(try GitClient.bring(&copy) == ["a.txt"])

        // The project went another way: nothing is taken, nothing is lost.
        try write("ONE\nmine\nTHREE\n", "a.txt", git.root)
        try write("ONE\nagent\nTHREE\n", "a.txt", copy.url)
        #expect(throws: GitCopyError.self) { _ = try GitClient.bring(&copy) }
        #expect(try read("a.txt", git.root) == "ONE\nmine\nTHREE\n")
        #expect(try GitClient.remove(copy))
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(try git.git(["show", "\(copy.branch):a.txt"]) == "ONE\nagent\nTHREE\n")
    }

    @Test func anUnusedCopyLeavesNothing() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let git = try repository(), id = UUID()
        let copy = try git.makeCopy(for: id, in: GitCopy.folder(of: id, in: base))
        #expect(try !GitClient.remove(copy))
        #expect(try git.git(["branch", "--list", "chillit/*"]).isEmpty)
        let nested = git.root.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        #expect(throws: GitCopyError.self) { _ = try GitClient(root: nested).makeCopy(for: UUID(), in: base.appendingPathComponent("x")) }
    }
}
