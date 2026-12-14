import Foundation
import Testing
@testable import ChillItCore

@Suite("LargeFileStoreTests")
struct LargeFileStoreTests {
    private func makeTempFile(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("chillit-large-\(UUID().uuidString)-\(name)")
    }

    @Test func indexesReadsAndTailsAppendedLines() throws {
        let url = makeTempFile("app.log")
        defer { try? FileManager.default.removeItem(at: url) }

        let initial = (0..<200).map { "line \($0): [INFO] hello" }.joined(separator: "\n") + "\n"
        try Data(initial.utf8).write(to: url)

        let store = try LargeFileStore(url: url)
        #expect(store.isFullyIndexed == true)
        #expect(store.lineCount == 201)
        #expect(store.line(at: 0) == "line 0: [INFO] hello")
        #expect(store.line(at: 130) == "line 130: [INFO] hello")
        #expect(store.line(at: 199) == "line 199: [INFO] hello")

        // Append more lines and verify Tail polling.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("line 200: [ERROR] crash\n".utf8))
        try handle.close()

        #expect(store.pollAppendedData() == true)
        #expect(store.lineCount == 202)
        #expect(store.line(at: 200) == "line 200: [ERROR] crash")
    }

    @Test func streamsFilterAndSearchWithSubstringAndRegex() throws {
        let url = makeTempFile("filter.log")
        defer { try? FileManager.default.removeItem(at: url) }

        let text = [
            "2026-12-14 [INFO] started",
            "2026-12-14 [WARN] slow query 123ms",
            "2026-12-14 [ERROR] timeout on user=42",
            "2026-12-14 [DEBUG] retry ok"
        ].joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: url)

        let store = try LargeFileStore(url: url)
        let subFiltered = store.filterLines(query: "error", isRegex: false, caseSensitive: false, cancelled: { false })
        #expect(subFiltered == [2])

        let regexFiltered = store.filterLines(query: #"user=\d+"#, isRegex: true, caseSensitive: true, cancelled: { false })
        #expect(regexFiltered == [2])

        let matches = store.streamSearch(query: "123ms", isRegex: false, caseSensitive: true, cancelled: { false })
        #expect(matches == [LargeFileMatch(line: 1, column: 29, length: 5)])
    }

    @Test func detectsLogLevels() {
        #expect(LogLevel.detect(in: "2026 [ERROR] boom") == .error)
        #expect(LogLevel.detect(in: "2026 [WARN] careful") == .warn)
        #expect(LogLevel.detect(in: "2026 [INFO] ready") == .info)
        #expect(LogLevel.detect(in: "2026 [DEBUG] detail") == .debug)
        #expect(LogLevel.detect(in: "plain text line") == nil)
    }

    @Test func workspaceFilesOpensLargeFileItemAboveThreshold() throws {
        let url = makeTempFile("big.log")
        defer { try? FileManager.default.removeItem(at: url) }
        try LargeFileStore.generateBenchmarkFile(at: url, sizeBytes: 512 * 1024)

        let item = try WorkspaceFiles.open(url, largeFileThresholdBytes: 256 * 1024)
        if case .largeFile(let openedURL, let size) = item {
            #expect(openedURL.lastPathComponent == url.lastPathComponent)
            #expect(size >= 512 * 1024)
        } else {
            Issue.record("Expected .largeFile item")
        }
    }

    @Test func largeFileSettingsRoundTrip() throws {
        var settings = EditorSettings()
        #expect(settings.largeFileModeEnabled == true)
        #expect(settings.largeFileThresholdMB == 20)
        settings.largeFileThresholdMB = 50
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.largeFileThresholdMB == 50)
    }
}
