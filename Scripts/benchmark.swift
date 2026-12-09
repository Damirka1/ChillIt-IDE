// Measures ChillIt IDE against the performance targets in the README and prints a
// Markdown table with p50 and p95 per scenario.
//
//   swift Scripts/benchmark.swift [--runs N] [--app PATH] [--edits N] [--keep]
//
// --app defaults to the release build (.build/release/ChillItIDE, or ChillItIDE.exe on
// Windows); build it first with `swift build -c release`. Each run starts the app with
// `-bench.*` options: it opens a generated project of 30,000 files, opens a 100 KiB or a
// 5 MiB Swift file and types while the project is still being indexed, then writes its
// timings and quits. The app never changes preferences, recent projects or the session
// during a run. The first launch is cold only if the system file cache is cold, so launch
// numbers mostly reflect warm starts.

import Foundation

struct Sample: Decodable {
    let scenario: String
    let milliseconds: [Double]
}

struct Options {
    var runs = 10
    var app: String?
    var edits = 40
    var keep = false
}

func parseOptions() -> Options {
    var options = Options()
    var arguments = CommandLine.arguments.dropFirst().makeIterator()
    while let argument = arguments.next() {
        switch argument {
        case "--runs": options.runs = arguments.next().flatMap(Int.init) ?? options.runs
        case "--app": options.app = arguments.next()
        case "--edits": options.edits = arguments.next().flatMap(Int.init) ?? options.edits
        case "--keep": options.keep = true
        default:
            FileHandle.standardError.write(Data("unknown option \(argument)\n".utf8))
            exit(2)
        }
    }
    return options
}

func swiftSource(bytes: Int) -> String {
    var text = ""
    var index = 0
    while text.utf8.count < bytes {
        text += """
        func generated\(index)(_ value: Int) -> Int {
            let doubled = value * 2 // step \(index)
            return doubled + \(index)
        }


        """
        index += 1
    }
    return String(decoding: text.utf8.prefix(bytes), as: UTF8.self)
}

/// A project with two source files and 300 folders of 100 files, so indexing takes a while.
func makeFixture(at root: URL) throws -> (small: URL, large: URL) {
    let fm = FileManager.default
    let sources = root.appendingPathComponent("Sources")
    try fm.createDirectory(at: sources, withIntermediateDirectories: true)
    let small = sources.appendingPathComponent("Small.swift")
    let large = sources.appendingPathComponent("Large.swift")
    try Data(swiftSource(bytes: 100 * 1024).utf8).write(to: small)
    try Data(swiftSource(bytes: 5 * 1024 * 1024).utf8).write(to: large)
    for folder in 0..<300 {
        let dir = root.appendingPathComponent(String(format: "many/d%03d", folder))
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in 0..<100 {
            try Data("let x = \(file)\n".utf8).write(to: dir.appendingPathComponent(String(format: "f%03d.swift", file)))
        }
    }
    return (small, large)
}

func run(app: String, folder: URL, file: URL, edits: Int, output: URL) throws -> [Sample] {
    try? FileManager.default.removeItem(at: output)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: app)
    process.arguments = ["-bench.output", output.path, "-bench.folder", folder.path,
                         "-bench.file", file.path, "-bench.edits", String(edits)]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    let deadline = Date().addingTimeInterval(180)
    while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
    if process.isRunning {
        process.terminate()
        throw NSError(domain: "benchmark", code: 1, userInfo: [NSLocalizedDescriptionKey: "the app did not finish in 3 minutes"])
    }
    let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
    let samples = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Sample.self, from: Data($0.utf8)) }
    if let error = samples.first(where: { $0.scenario.hasPrefix("error") }) {
        throw NSError(domain: "benchmark", code: 2, userInfo: [NSLocalizedDescriptionKey: error.scenario])
    }
    return samples
}

func percentile(_ values: [Double], _ p: Double) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let rank = Int((p / 100 * Double(sorted.count)).rounded(.up))
    return sorted[max(0, min(sorted.count - 1, rank - 1))]
}

func format(_ value: Double?) -> String {
    guard let value else { return "–" }
    return value >= 1000 ? String(format: "%.2f s", value / 1000) : String(format: "%.0f ms", value)
}

let options = parseOptions()
#if os(Windows)
let defaultApp = ".build/release/ChillItIDE.exe"
#else
let defaultApp = ".build/release/ChillItIDE"
#endif
let app = options.app ?? defaultApp
guard FileManager.default.isExecutableFile(atPath: app) else {
    FileHandle.standardError.write(Data("\(app) not found; run `swift build -c release` first or pass --app\n".utf8))
    exit(1)
}

let work = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-bench-\(UUID().uuidString)")
let project = work.appendingPathComponent("project")
print("Creating the fixture in \(work.path)…")
let files = try makeFixture(at: project)
defer { if !options.keep { try? FileManager.default.removeItem(at: work) } }

var launch: [Double] = [], openSmall: [Double] = [], openLarge: [Double] = []
var typing: [Double] = [], typingWhileIndexing: [Double] = []
for index in 1...options.runs {
    for (file, isLarge) in [(files.small, false), (files.large, true)] {
        let output = work.appendingPathComponent("run-\(index)-\(isLarge ? "large" : "small").jsonl")
        let samples: [Sample]
        do {
            samples = try run(app: app, folder: project, file: file, edits: options.edits, output: output)
        } catch {
            FileHandle.standardError.write(Data("run \(index) failed: \(error.localizedDescription)\n".utf8))
            continue
        }
        for sample in samples {
            switch sample.scenario {
            case "launch": launch += sample.milliseconds
            case "open": if isLarge { openLarge += sample.milliseconds } else { openSmall += sample.milliseconds }
            case "typing": typing += sample.milliseconds
            case "typingWhileIndexing": typingWhileIndexing += sample.milliseconds
            default: break
            }
        }
    }
    print("Run \(index) of \(options.runs) done")
}

// Typing is timed from the edit to the next frame callback, so it includes the wait for
// the next display refresh. Samples taken while the index was still building are the
// target scenario; all keystrokes are shown for comparison.
let rows: [(String, Double, [Double])] = [
    ("Cold launch to a window ready for input", 1000, launch),
    ("Open a local 100 KiB UTF-8 file", 100, openSmall),
    ("Open a local 5 MiB UTF-8 file", 300, openLarge),
    ("Input event to visible text change during indexing", 32, typingWhileIndexing),
    ("Input event to visible text change (all keystrokes)", 32, typing),
]
print("")
print("| Scenario | Target | p50 | p95 | Samples | Result |")
print("| --- | ---: | ---: | ---: | ---: | --- |")
var failed = false
for (name, target, values) in rows {
    let p95 = percentile(values, 95)
    let result = p95.map { $0 <= target ? "pass" : "fail" } ?? "no data"
    if result != "pass" { failed = true }
    print("| \(name) | ≤ \(format(target)) | \(format(percentile(values, 50))) | \(format(p95)) | \(values.count) | \(result) |")
}
exit(failed ? 1 : 0)
