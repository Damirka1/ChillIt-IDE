@testable import ChillItCore
import Foundation
import Testing

struct WorkspaceFileOperationsTests {
    private func temp() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ops-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test
    func validatesNames() {
        #expect(WorkspaceFileOperations.isValidName("main.swift"))
        #expect(WorkspaceFileOperations.isValidName(".gitignore"))
        #expect(WorkspaceFileOperations.isValidName("файл.txt"))
        for bad in ["", " a", "a/b", "a:b", "what?", "con", "NUL.txt", "trailing.", ".."] {
            #expect(!WorkspaceFileOperations.isValidName(bad), "\(bad)")
        }
    }

    @Test
    func stemRangeSkipsTheExtension() {
        #expect(WorkspaceFileOperations.stemRange(of: "untitled.txt") == 0..<8)
        #expect(WorkspaceFileOperations.stemRange(of: ".gitignore") == 0..<10)
        #expect(WorkspaceFileOperations.stemRange(of: "Makefile") == 0..<8)
    }

    @Test
    func createsRenamesAndTrashes() throws {
        let folder = try temp()
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = WorkspaceFileOperations.uniqueName("untitled", extension: "txt", in: folder)
        #expect(name == "untitled.txt")
        let file = try WorkspaceFileOperations.createFile(named: name, in: folder)
        #expect(WorkspaceFileOperations.uniqueName("untitled", extension: "txt", in: folder) == "untitled 2.txt")
        #expect(throws: WorkspaceFileOperations.Failure.alreadyExists("untitled.txt")) {
            try WorkspaceFileOperations.createFile(named: "untitled.txt", in: folder)
        }

        let renamed = try WorkspaceFileOperations.rename(file, to: "notes.md")
        #expect(renamed.lastPathComponent == "notes.md")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let upper = try WorkspaceFileOperations.rename(renamed, to: "NOTES.md")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains("NOTES.md"))

        let sub = try WorkspaceFileOperations.createFolder(named: "src", in: folder)
        #expect(throws: WorkspaceFileOperations.Failure.self) { try WorkspaceFileOperations.rename(upper, to: "src") }
        try WorkspaceFileOperations.moveToTrash(sub)
        try WorkspaceFileOperations.moveToTrash(upper)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
