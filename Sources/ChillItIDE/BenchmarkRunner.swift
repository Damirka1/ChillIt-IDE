import AlloyApp
import ChillItCore
import Foundation

/// Measures the performance targets from the README inside the running app.
///
/// Enabled with `-bench.output <file>`; `-bench.folder` and `-bench.file` choose what to
/// open, `-bench.edits` how many keystrokes to time, and `-bench.largeFile <MB>` runs the
/// large-file benchmark (e.g. 1024 for a 1 GB log file). Results are written to the output
/// file as JSON lines (one `Benchmark.Sample` per scenario) and the app quits. Preferences
/// are read-only meanwhile, so runs leave recent projects and the session alone.
@MainActor
final class BenchmarkRunner {
    struct Options {
        let output: String
        let folder: String?
        let file: String?
        let edits: Int
        let largeFileMB: Int?

        static func fromDefaults() -> Options? {
            let defaults = UserDefaults.standard
            guard let output = defaults.string(forKey: "bench.output"), !output.isEmpty else { return nil }
            let edits = defaults.integer(forKey: "bench.edits")
            let largeFileMB = defaults.integer(forKey: "bench.largeFile")
            return Options(
                output: output,
                folder: defaults.string(forKey: "bench.folder"),
                file: defaults.string(forKey: "bench.file"),
                edits: edits > 0 ? edits : 40,
                largeFileMB: largeFileMB > 0 ? largeFileMB : nil
            )
        }
    }

    private enum Phase {
        case launching(frames: Int)
        case openingFolder
        case openingFile(started: Double, shownAt: Double?)
        case openingLargeFile(started: Double, shownAt: Double?, baselineRSS: UInt64, targetPath: String)
        case scrollingLargeFile(started: Double, baselineRSS: UInt64)
        case typing(pendingSince: Double?)
        case done
    }

    private let options: Options
    private var phase = Phase.launching(frames: 0)
    private var samples: [Benchmark.Sample] = []
    private var typing: [Double] = []
    private var typingWhileIndexing: [Double] = []
    private let deadline = Benchmark.now() + 120_000
    private var notes: [String] = []
    private var generatedTempFile: URL?
    private var memorySampler = ProcessSampler(pid: UInt32(ProcessInfo.processInfo.processIdentifier))

    init(options: Options) {
        self.options = options
        Preferences.isReadOnly = true
    }

    /// Call once per frame after the workspace has updated; returns true when finished.
    func frame(_ window: WorkspaceWindow) -> Bool {
        if Benchmark.now() > deadline, !isDone {
            notes.append("timed out")
            finish()
            return true
        }
        switch phase {
        case .launching(let frames):
            // The second frame callback runs after the first frame was presented.
            guard frames >= 1 else {
                phase = .launching(frames: frames + 1)
                return false
            }
            if let launch = Benchmark.millisecondsSinceProcessStart() {
                samples.append(.init(scenario: "launch", milliseconds: [launch]))
            }
            if let folder = options.folder {
                window.open(path: folder)
                phase = .openingFolder
            } else {
                startOpeningFile(window)
            }
        case .openingFolder:
            if !window.isOpening, window.openFolder != nil { startOpeningFile(window) }
        case .openingFile(let started, let shownAt):
            if shownAt != nil {
                // This callback follows the frame that drew the document.
                samples.append(.init(scenario: "open", milliseconds: [Benchmark.now() - started]))
                phase = .typing(pendingSince: nil)
            } else if !window.isOpening, let shown = window.displayedDocumentURL,
                      let file = options.file, Self.samePath(shown.path, file) {
                phase = .openingFile(started: started, shownAt: Benchmark.now())
            }
        case .openingLargeFile(let started, let shownAt, let baselineRSS, let targetPath):
            if shownAt != nil {
                samples.append(.init(scenario: "largeFileOpen", milliseconds: [Benchmark.now() - started]))
                let scrollStarted = Benchmark.now()
                window.activeLargeFilePane?.scrollToEnd()
                phase = .scrollingLargeFile(started: scrollStarted, baselineRSS: baselineRSS)
            } else if !window.isOpening, let shown = window.displayedDocumentURL,
                      Self.samePath(shown.path, targetPath) {
                phase = .openingLargeFile(started: started, shownAt: Benchmark.now(), baselineRSS: baselineRSS, targetPath: targetPath)
            }
        case .scrollingLargeFile(let started, let baselineRSS):
            samples.append(.init(scenario: "largeFileScrollToEnd", milliseconds: [Benchmark.now() - started]))
            if let currentRSS = memorySampler.sample()?.residentBytes {
                let deltaBytes = currentRSS > baselineRSS ? currentRSS - baselineRSS : 0
                let deltaMB = Double(deltaBytes) / (1024.0 * 1024.0)
                samples.append(.init(scenario: "largeFileMemoryMB", milliseconds: [deltaMB]))
            }
            finish()
            return true
        case .typing(let pendingSince):
            if let pendingSince {
                let latency = Benchmark.now() - pendingSince
                typing.append(latency)
                if window.isIndexing { typingWhileIndexing.append(latency) }
            }
            if typing.count >= options.edits {
                finish()
                return true
            }
            window.benchmarkType("x")
            phase = .typing(pendingSince: Benchmark.now())
        case .done:
            return true
        }
        return false
    }

    private var isDone: Bool { if case .done = phase { true } else { false } }

    private func startOpeningFile(_ window: WorkspaceWindow) {
        if let largeFileMB = options.largeFileMB {
            let targetPath: String
            if let existing = options.file {
                targetPath = existing
            } else {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("chillit-bench-\(UUID().uuidString).log")
                do {
                    try LargeFileStore.generateBenchmarkFile(at: url, sizeBytes: Int64(largeFileMB) * 1024 * 1024)
                    generatedTempFile = url
                    targetPath = url.path
                } catch {
                    notes.append("failed to generate large file: \(error.localizedDescription)")
                    finish()
                    return
                }
            }
            let baselineRSS = memorySampler.sample()?.residentBytes ?? 0
            let started = Benchmark.now()
            window.open(path: targetPath)
            phase = .openingLargeFile(started: started, shownAt: nil, baselineRSS: baselineRSS, targetPath: targetPath)
            return
        }
        guard let file = options.file else {
            finish()
            return
        }
        let started = Benchmark.now()
        window.open(path: file)
        phase = .openingFile(started: started, shownAt: nil)
    }

    private func finish() {
        phase = .done
        if let temp = generatedTempFile {
            try? FileManager.default.removeItem(at: temp)
            generatedTempFile = nil
        }
        if !typing.isEmpty { samples.append(.init(scenario: "typing", milliseconds: typing)) }
        if !typingWhileIndexing.isEmpty {
            samples.append(.init(scenario: "typingWhileIndexing", milliseconds: typingWhileIndexing))
        }
        var lines = samples.map { $0.jsonLine() }
        if !notes.isEmpty { lines.append(Benchmark.Sample(scenario: "error: " + notes.joined(separator: ", "), milliseconds: []).jsonLine()) }
        let text = lines.joined(separator: "\n") + "\n"
        try? Data(text.utf8).write(to: URL(fileURLWithPath: (options.output as NSString).expandingTildeInPath))
    }

    private static func samePath(_ a: String, _ b: String) -> Bool {
        let resolve = { (path: String) in
            URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL.path
        }
        return resolve(a).caseInsensitiveCompare(resolve(b)) == .orderedSame
    }
}
