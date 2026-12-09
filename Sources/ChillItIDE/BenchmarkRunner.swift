import AlloyApp
import ChillItCore
import Foundation

/// Measures the performance targets from the README inside the running app.
///
/// Enabled with `-bench.output <file>`; `-bench.folder` and `-bench.file` choose what to
/// open and `-bench.edits` how many keystrokes to time. Results are written to the output
/// file as JSON lines (one `Benchmark.Sample` per scenario) and the app quits. Preferences
/// are read-only meanwhile, so runs leave recent projects and the session alone.
@MainActor
final class BenchmarkRunner {
    struct Options {
        let output: String
        let folder: String?
        let file: String?
        let edits: Int

        static func fromDefaults() -> Options? {
            let defaults = UserDefaults.standard
            guard let output = defaults.string(forKey: "bench.output"), !output.isEmpty else { return nil }
            let edits = defaults.integer(forKey: "bench.edits")
            return Options(output: output, folder: defaults.string(forKey: "bench.folder"),
                           file: defaults.string(forKey: "bench.file"), edits: edits > 0 ? edits : 40)
        }
    }

    private enum Phase {
        case launching(frames: Int)
        case openingFolder
        case openingFile(started: Double, shownAt: Double?)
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
