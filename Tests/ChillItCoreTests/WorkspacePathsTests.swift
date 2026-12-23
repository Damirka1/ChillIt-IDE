@testable import ChillItCore
import Foundation
import Testing

struct WorkspacePathsTests {
    @Test
    func stripsSlashBeforeWindowsDrive() {
        #expect(WorkspacePaths.display(path: "/D:/Swift/ChillIt IDE/") == "D:/Swift/ChillIt IDE")
        #expect(WorkspacePaths.display(path: "/Users/me/App") == "/Users/me/App")
        #expect(WorkspacePaths.display(path: "/") == "/")
    }

    @Test
    func relativePathInsideFolder() {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("proj")
        let file = folder.appendingPathComponent("Sources/main.swift")
        #expect(WorkspacePaths.relative(file, to: folder) == "Sources/main.swift")
        let sibling = folder.deletingLastPathComponent().appendingPathComponent("project2/a.swift")
        #expect(WorkspacePaths.relative(sibling, to: folder) == nil)
    }

    @Test
    func parsesGitHead() {
        #expect(WorkspaceGit.parseHead("ref: refs/heads/feature/ui\n") == "feature/ui")
        #expect(WorkspaceGit.parseHead("3f2a9c1d0e5b\n") == "3f2a9c1")
        #expect(WorkspaceGit.parseHead("") == nil)
    }

    @Test
    func readsBranchFromRepositoryAbove() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("Sources/App")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileIOGate.write(Data("ref: refs/heads/dev\n".utf8), to: root.appendingPathComponent(".git/HEAD"))
        #expect(WorkspaceGit.branch(containing: nested) == "dev")
    }

    #if os(macOS)
    /// Git and folder listings say `/private/var`, Foundation `/var`: one file must have one key.
    @Test func systemFoldersOfMacOSHaveOneSpelling() {
        func display(_ path: String) -> String { WorkspacePaths.display(URL(fileURLWithPath: path)) }
        #expect(display("/private/var/folders/a/b.txt") == "/var/folders/a/b.txt")
        #expect(display("/private/tmp") == "/tmp")
        #expect(display("/private/tmpfiles/a") == "/private/tmpfiles/a")
        #expect(display("/private/other/a") == "/private/other/a")
        #expect(display("/Users/a/private/var/b") == "/Users/a/private/var/b")
        #expect(WorkspacePaths.relative(URL(fileURLWithPath: "/private/tmp/p/a.txt"), to: URL(fileURLWithPath: "/tmp/p")) == "a.txt")
        // Language servers get the real path under either spelling, and their answers come back as the one key.
        for path in ["/tmp/a.c", "/private/tmp/a.c"] {
            let uri = LSPText.uri(for: URL(fileURLWithPath: path))
            #expect(uri == "file:///private/tmp/a.c")
            #expect(LSPText.url(forURI: uri).map(WorkspacePaths.display) == "/tmp/a.c")
        }
    }
    #endif
}
