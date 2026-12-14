import Foundation
import Testing
@testable import ChillItCore

@Suite("LocalHistoryTests")
struct LocalHistoryTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chillit-local-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func deduplicatesContentByHashAndSkipsOversizedFiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LocalHistoryStore(
            root: dir.appendingPathComponent("store", isDirectory: true),
            policy: LocalHistoryPolicy(maxAgeDays: 30, maxTotalBytes: 1024 * 1024, maxFileBytes: 1024)
        )
        let fileA = dir.appendingPathComponent("a.swift")
        let fileB = dir.appendingPathComponent("b.swift")
        let payload = Data("let x = 1\n".utf8)

        let e1 = store.record(url: fileA, content: payload, label: "Saved")
        let e2 = store.record(url: fileA, content: payload, label: "Saved")
        let e3 = store.record(url: fileB, content: payload, label: "Saved")

        #expect(e1 != nil)
        #expect(e1?.id == e2?.id) // identical consecutive content deduplicated
        #expect(e3?.contentHash == e1?.contentHash)
        #expect(store.storedBlobCount == 1) // single shared blob on disk

        let big = Data(repeating: 0x41, count: 2048)
        #expect(store.record(url: fileA, content: big, label: "Saved") == nil)
    }

    @Test func prunesByAgeAndTotalBytes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LocalHistoryStore(
            root: dir.appendingPathComponent("store", isDirectory: true),
            policy: LocalHistoryPolicy(maxAgeDays: 10, maxTotalBytes: 64 * 1024, maxFileBytes: 50 * 1024)
        )
        let file = dir.appendingPathComponent("log.txt")
        let now = Date()
        let oldDate = now.addingTimeInterval(-20 * 86_400)

        store.record(url: file, content: Data("old".utf8), label: "Saved", at: oldDate)
        store.record(url: file, content: Data(repeating: 65, count: 40_000), label: "Saved", at: now.addingTimeInterval(-60))
        store.record(url: file, content: Data(repeating: 66, count: 40_000), label: "Saved", at: now)

        store.prune(now: now)
        let remaining = store.entries(for: file)
        #expect(remaining.count == 1)
        #expect(remaining[0].byteSize == 40_000)
        #expect(store.storedBlobCount == 1)
    }

    @Test func tracksFolderHistoryAndDeletedFiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let project = dir.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let keptFile = project.appendingPathComponent("kept.swift")
        let deletedFile = project.appendingPathComponent("gone.swift")
        try Data("let kept = 1\n".utf8).write(to: keptFile)
        try Data("let gone = 2\n".utf8).write(to: deletedFile)

        let store = LocalHistoryStore(root: dir.appendingPathComponent("store", isDirectory: true))
        store.recordFile(at: keptFile, label: "Saved")
        store.recordFile(at: deletedFile, label: "Before delete", wasDeleted: true)
        try FileManager.default.removeItem(at: deletedFile)

        let folderEntries = store.entries(inFolder: project)
        #expect(folderEntries.count == 2)
        let deleted = store.deletedFiles(inFolder: project)
        #expect(deleted.count == 1)
        #expect(deleted[0].fileName == "gone.swift")
        #expect(store.text(for: deleted[0]) == "let gone = 2\n")

        // Verify persistence reloads cleanly from append-only index.jsonl in a fresh store instance.
        let reloaded = LocalHistoryStore(root: store.root)
        #expect(reloaded.entries(inFolder: project).count == 2)
        #expect(reloaded.deletedFiles(inFolder: project).count == 1)
    }

    @Test func capturesBytesSynchronouslyBeforeImmediateDelete() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-hist-sync-\(UUID().uuidString)")
        let project = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-proj-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: project)
        }

        let file = project.appendingPathComponent("ephemeral.swift")
        try "let important = 42\n".write(to: file, atomically: false, encoding: .utf8)

        let data = try #require(LocalHistoryStore.readSnapshotData(at: file, maxFileBytes: 1024 * 1024))
        // Immediately delete before recording.
        try FileManager.default.removeItem(at: file)

        let store = LocalHistoryStore(root: root)
        let entry = try #require(store.record(url: file, content: data, label: "Before delete", wasDeleted: true))
        #expect(store.text(for: entry) == "let important = 42\n")
        #expect(store.deletedFiles(inFolder: project).count == 1)
    }

    @Test func generatesUnifiedDiffAndParsesBack() {
        let old = "line1\nline2\nline3\n"
        let new = "line1\nline2_modified\nline3\nline4\n"
        let unified = ParsedDiff.generateUnified(old: old, new: new)
        let parsed = ParsedDiff.parse(unified)
        #expect(parsed.addedCount == 2)
        #expect(parsed.removedCount == 1)
        #expect(parsed.hunks.count == 1)
    }

    @Test func localHistorySettingsRoundTrip() throws {
        var settings = EditorSettings()
        #expect(settings.localHistoryEnabled == true)
        settings.localHistoryEnabled = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.localHistoryEnabled == false)
    }
}
