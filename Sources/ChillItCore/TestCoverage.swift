import Foundation

/// How many times the tests ran each line, by the full path of the file. Lines without code are absent.
public struct TestCoverage: Sendable, Equatable {
    public private(set) var files: [String: [Int: Int]] = [:]

    public init(files: [String: [Int: Int]] = [:]) { self.files = files }

    public static func share(_ lines: [Int: Int]) -> Double {
        lines.isEmpty ? 0 : Double(lines.values.count { $0 > 0 }) / Double(lines.count)
    }

    public var share: Double {
        let all = files.values.reduce(into: (hit: 0, all: 0)) { $0.hit += $1.values.count { $0 > 0 }; $0.all += $1.count }
        return all.all == 0 ? 0 : Double(all.hit) / Double(all.all)
    }

    mutating func merge(_ other: TestCoverage) {
        for (path, lines) in other.files { files[path, default: [:]].merge(lines, uniquingKeysWith: max) }
    }

    /// Only the project's own code: no tests, dependencies or generated files.
    func own(in folder: URL) -> TestCoverage {
        let ignored: Set<String> = [".build", "build", "tests", "test", "testing", "node_modules", ".venv", "venv", "obj", "bin", "site-packages"]
        let real = folder.resolvingSymlinksInPath()
        var result = TestCoverage()
        for (path, lines) in files where !lines.isEmpty {
            let url = URL(fileURLWithPath: path)
            guard let relative = WorkspacePaths.relative(url, to: folder) ?? WorkspacePaths.relative(url.resolvingSymlinksInPath(), to: real) else { continue }
            let parts = relative.lowercased().split(separator: "/")
            guard let name = parts.last, !parts.dropLast().contains(where: { ignored.contains(String($0)) || $0.hasSuffix(".tests") }),
                  !name.hasPrefix("test_"), !name.hasSuffix("_test.py"), name != "conftest.py" else { continue }
            // The compiler may know the folder by another name than the project does.
            result.files[WorkspacePaths.display(folder.appendingPathComponent(relative))] = lines
        }
        return result
    }

    // MARK: - Reports

    /// `llvm-cov export`: regions as changes of the count, not lines.
    static func llvm(_ data: Data) -> TestCoverage {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data) else { return TestCoverage() }
        var result = TestCoverage()
        for file in root["data"]?.arrayValue?.first?["files"]?.arrayValue ?? [] {
            guard let path = file["filename"]?.stringValue else { continue }
            struct Segment { var line = 0, count = 0, hasCount = false, isEntry = false, isGap = false }
            let segments = (file["segments"]?.arrayValue ?? []).compactMap { value -> Segment? in
                guard let item = value.arrayValue, item.count >= 5 else { return nil }
                return Segment(line: item[0].intValue ?? 0, count: item[2].intValue ?? 0, hasCount: item[3].boolValue == true,
                               isEntry: item[4].boolValue == true, isGap: item.count > 5 && item[5].boolValue == true)
            }
            guard let first = segments.first?.line, let last = segments.last?.line, first <= last else { continue }
            let byLine = Dictionary(grouping: segments, by: \.line)
            var lines: [Int: Int] = [:]
            var wrapped: Segment?
            for line in first...last {
                let here = byLine[line] ?? []
                let entries = here.filter { $0.isEntry && $0.hasCount && !$0.isGap }
                let isSkipped = here.first.map { !$0.hasCount && $0.isEntry } ?? false
                if !isSkipped, wrapped?.hasCount == true || !entries.isEmpty {
                    lines[line] = max(wrapped?.hasCount == true ? wrapped?.count ?? 0 : 0, entries.map(\.count).max() ?? 0)
                }
                if let end = here.last { wrapped = end }
            }
            result.files[path] = lines
        }
        return result
    }

    /// The JSON report of Python's `coverage`.
    static func python(_ data: Data, in folder: URL) -> TestCoverage {
        guard let files = (try? JSONDecoder().decode(JSONValue.self, from: data))?["files"]?.objectValue else { return TestCoverage() }
        var result = TestCoverage()
        for (path, file) in files {
            var lines: [Int: Int] = [:]
            for line in file["missing_lines"]?.arrayValue ?? [] { if let line = line.intValue { lines[line] = 0 } }
            for line in file["executed_lines"]?.arrayValue ?? [] { if let line = line.intValue { lines[line] = 1 } }
            let url = path.hasPrefix("/") || path.dropFirst().first == ":" ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
            result.files[WorkspacePaths.display(url.standardizedFileURL)] = lines
        }
        return result
    }

    /// Cobertura XML, which `dotnet test` writes.
    static func cobertura(_ url: URL, in folder: URL) throws -> TestCoverage {
        guard let root = try TestReportXML.read(url) else { return TestCoverage() }
        let sources = root.elements("source").map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var result = TestCoverage()
        for item in root.elements("class") {
            guard let name = item.attributes["filename"] else { continue }
            let isFull = name.hasPrefix("/") || name.dropFirst().first == ":"
            let places = isFull ? [URL(fileURLWithPath: name)]
                : (sources.map { URL(fileURLWithPath: $0) } + [folder]).map { $0.appendingPathComponent(name) }
            guard let place = places.first(where: { FileManager.default.fileExists(atPath: $0.path) }) ?? places.first else { continue }
            var lines: [Int: Int] = [:]
            // The methods repeat the lines of the class.
            for line in item.child("lines")?.elements("line") ?? [] {
                if let number = line.attributes["number"].flatMap(Int.init) { lines[number] = Int(line.attributes["hits"] ?? "") ?? 0 }
            }
            result.merge(TestCoverage(files: [WorkspacePaths.display(place.standardizedFileURL): lines]))
        }
        return result
    }

    /// JaCoCo XML names files by package: `files` are the project's, to find the real ones.
    static func jacoco(_ url: URL, files: [URL]) throws -> TestCoverage {
        guard let root = try TestReportXML.read(url) else { return TestCoverage() }
        let byName = Dictionary(grouping: files, by: \.lastPathComponent)
        var result = TestCoverage()
        for package in root.elements("package") {
            for file in package.elements("sourcefile") {
                guard let name = file.attributes["name"], let candidates = byName[name] else { continue }
                let suffix = "/" + [package.attributes["name"] ?? "", name].filter { !$0.isEmpty }.joined(separator: "/")
                guard let place = candidates.first(where: { $0.path.hasSuffix(suffix) }) ?? (candidates.count == 1 ? candidates.first : nil) else { continue }
                var lines: [Int: Int] = [:]
                for line in file.elements("line") {
                    if let number = line.attributes["nr"].flatMap(Int.init) { lines[number] = Int(line.attributes["ci"] ?? "") ?? 0 }
                }
                result.merge(TestCoverage(files: [WorkspacePaths.display(place): lines]))
            }
        }
        return result
    }
}
