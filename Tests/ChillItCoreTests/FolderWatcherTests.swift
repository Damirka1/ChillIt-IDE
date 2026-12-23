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

    /// A folder made later is watched too, with what is in it already.
    @Test func followsNewFolders() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let count = Mutex(0)
        let watcher = FolderWatcher(folder, ignoring: ["bin"]) { _ in count.withLock { $0 += 1 } }
        #expect(watcher != nil)
        func grows(_ action: () throws -> Void) async throws -> Bool {
            try await Task.sleep(for: .seconds(1.5))
            count.withLock { $0 = 0 }
            try action()
            for _ in 0..<100 where count.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(100)) }
            return count.withLock { $0 } > 0
        }
        let deep = folder.appendingPathComponent("a/b/c", isDirectory: true)
        #expect(try await grows { try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true) })
        #expect(try await grows { try FileIOGate.write(Data("1".utf8), to: deep.appendingPathComponent("x.txt")) })
        withExtendedLifetime(watcher) {}
    }
}
