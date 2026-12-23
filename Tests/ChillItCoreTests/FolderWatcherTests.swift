@testable import ChillItCore
import Foundation
import Synchronization
import Testing

struct FolderWatcherTests {
    @Test func ignoresToolsAndTheInsidesOfGit() {
        func matters(_ path: String) -> Bool { FolderWatcher.matters(path, ignoring: ["node_modules", "bin"]) }
        #expect(matters("src/main.swift"))
        #expect(matters(".gitignore"))
        #expect(matters(".git/index"))
        #expect(matters(".git/refs/heads/main"))
        #expect(!matters(".git/index.lock"))
        #expect(!matters(".git/objects/ab/cd"))
        #expect(!matters(".git"))
        #expect(!matters("web/node_modules/a/index.js"))
        #expect(!matters("bin"))
    }

    #if !os(Linux)
    @Test func reportsChangesOnceTheyPause() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("папка/bin"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("папка/a.txt")
        let changes = Mutex<[FolderWatcher.Change]>([])
        func next() async throws -> FolderWatcher.Change? {
            for _ in 0..<150 {
                if let first = changes.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return first }
                try await Task.sleep(for: .milliseconds(100))
            }
            return nil
        }
        var watcher = FolderWatcher(folder, ignoring: ["bin"]) { change in changes.withLock { $0.append(change) } }
        #expect(watcher != nil)
        // macOS may still tell about what was made just before.
        try await Task.sleep(for: .seconds(1.5))
        changes.withLock { $0.removeAll() }

        for index in 0..<20 { try FileIOGate.write(Data("\(index)".utf8), to: folder.appendingPathComponent("папка/\(index).txt")) }
        try FileIOGate.write(Data("1".utf8), to: file)
        #expect(try await next()?.affectsList == true)
        #expect(changes.withLock { $0.isEmpty })

        // Nothing about folders of tools.
        try FileIOGate.write(Data("1".utf8), to: folder.appendingPathComponent("папка/bin/tool"))
        try await Task.sleep(for: .seconds(1.5))
        #expect(changes.withLock { $0.isEmpty })

        // The folder is free once the watcher is gone.
        watcher = nil
        try FileManager.default.removeItem(at: folder)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
    #endif
}
