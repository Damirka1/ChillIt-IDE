import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum TestReportParser {
    static func swiftList(_ output: String) -> [TestCaseResult] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            guard let split = line.lastIndex(of: "/"),
                  !line[..<split].isEmpty, !line[..<split].contains(where: \.isWhitespace),
                  !line.hasPrefix("/") else { return nil }
            let suite = String(line[..<split])
            let name = String(line[line.index(after: split)...])
            guard !name.isEmpty else { return nil }
            return TestCaseResult(suite: suite, name: name, selector: String(line))
        }
    }

    static func dotnetList(_ output: String) -> [TestCaseResult] {
        var listing = false
        var result: [TestCaseResult] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let value = line.trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("The following Tests are available") {
                listing = true
                continue
            }
            guard listing else { continue }
            guard line.hasPrefix("    ") else { listing = false; continue }
            if let split = value.prefix(while: { $0 != "(" }).lastIndex(of: ".") {
                let suite = String(value[..<split])
                result.append(TestCaseResult(suite: suite, name: String(value[value.index(after: split)...]),
                                             selector: value))
            }
        }
        return result
    }

    private static let xcCasePattern = try! NSRegularExpression(
        pattern: #"^Test Case '([^']+)' (passed|failed|skipped) \(([^ ]+) seconds?\)"#
    )

    static func xctestConsole(_ console: String) -> [TestCaseResult] {
        var observations: [String]?
        return console.split(whereSeparator: \.isNewline).compactMap { subsequence in
            let line = String(subsequence)
            if line.hasPrefix("Test Case '") && line.hasSuffix("' started.") {
                observations = []
                return nil
            }
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = xcCasePattern.firstMatch(in: line, range: range),
                  let identifierRange = Range(match.range(at: 1), in: line),
                  let outcomeRange = Range(match.range(at: 2), in: line),
                  let durationRange = Range(match.range(at: 3), in: line) else {
                observations?.append(line)
                return nil
            }
            let identifier = line[identifierRange]
            let components: (suite: Substring, method: Substring)
            if identifier.hasPrefix("-["), identifier.hasSuffix("]"), let split = identifier.lastIndex(of: " ") {
                components = (identifier.dropFirst(2)[..<split], identifier[identifier.index(after: split)...].dropLast())
            } else if let split = identifier.lastIndex(of: ".") {
                components = (identifier[..<split], identifier[identifier.index(after: split)...])
            } else {
                return nil
            }
            let status: TestCaseResult.Status = switch line[outcomeRange] {
            case "failed": .failed
            case "skipped": .skipped
            default: .passed
            }
            let details = observations?.joined(separator: "\n") ?? ""
            observations = nil
            return TestCaseResult(suite: String(components.suite), name: String(components.method),
                                  selector: "\(components.suite)/\(components.method)", status: status,
                                  duration: TimeInterval(line[durationRange]), output: details,
                                  location: sourceLocation(in: details))
        }
    }

    static func pytestCollection(_ url: URL) throws -> [TestCaseResult] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        struct Item: Decodable {
            let id: String
            let path: String
            let line: Int
        }
        let tests = try JSONDecoder().decode([Item].self, from: FileIOGate.read(url))
        return tests.map { item in
            let parts = pytestParts(item.id)
            return TestCaseResult(suite: parts.suite, name: parts.name, selector: item.id,
                                  location: TestSourceLocation(path: item.path, line: item.line))
        }
    }

    private static func pytestParts(_ id: String) -> (suite: String, name: String) {
        // Pytest permits '::' inside a parameter ID. Only split the file and class section.
        let start = id.range(of: "::")?.upperBound ?? id.startIndex
        let parameterStart = id[start...].firstIndex(of: "[") ?? id.endIndex
        guard let separator = id[..<parameterStart].range(of: "::", options: .backwards) else {
            return (id, id)
        }
        return (String(id[..<separator.lowerBound]), String(id[separator.upperBound...]))
    }

    static func ctestList(_ output: String, source: URL) -> [TestCaseResult] {
        guard let start = output.firstIndex(of: "{"),
              let json = JSONValue.decode(Data(output[start...].utf8)) else { return [] }
        let graph = json["backtraceGraph"]
        let nodes = graph?["nodes"]?.arrayValue ?? []
        let files = graph?["files"]?.arrayValue ?? []
        return (json["tests"]?.arrayValue ?? []).compactMap { test in
            guard let name = test["name"]?.stringValue else { return nil }
            var location: TestSourceLocation?
            if let backtrace = test["backtrace"]?.intValue, nodes.indices.contains(backtrace),
               let file = nodes[backtrace]["file"]?.intValue, files.indices.contains(file),
               let path = files[file].stringValue, let line = nodes[backtrace]["line"]?.intValue {
                let fullPath = URL(fileURLWithPath: path, relativeTo: source).standardizedFileURL.path
                location = TestSourceLocation(path: fullPath, line: line)
            }
            return TestCaseResult(suite: "CTest", name: name, selector: name, location: location)
        }
    }

    static func junit(_ url: URL, kind: TestTarget.Kind, scope: String = "", console: String = "",
                      collection: [TestCaseResult] = [], discovery: Bool = false) throws -> [TestCaseResult] {
        guard let root = try TestReportXML.read(url) else { return [] }
        let bySelector = Dictionary(collection.compactMap { test in test.selector.map { ($0, test) } },
                                    uniquingKeysWith: { first, _ in first })
        return root.elements("testcase").compactMap { item in
            guard let name = item.attributes["name"] else { return nil }
            let className = item.attributes["classname"] ?? ""
            let property = item.elements("property").first { $0.attributes["name"] == "chillit.nodeid" }
            let nodeID = property?.attributes["value"]
            let collected = (kind == .pytest ? nodeID : name).flatMap { bySelector[$0] }
            let failure = item.child("failure") ?? item.child("error")
            let skipped = item.child("skipped")
            let status: TestCaseResult.Status
            if discovery { status = .notRun }
            else if failure != nil || item.attributes["status"] == "fail" { status = .failed }
            else if skipped != nil || item.attributes["status"] == "notrun" { status = .skipped }
            else { status = .passed }

            var details = joined([failure?.attributes["message"], failure?.text, skipped?.attributes["message"],
                                  skipped?.text, item.child("system-out")?.text, item.child("system-err")?.text])
            if kind == .swift && status == .failed && !console.isEmpty {
                details = joined([details, swiftFailure(in: console, testName: name)])
            }

            let suite: String
            let selector: String?
            switch kind {
            case .swift:
                suite = className.isEmpty ? "Swift" : className
                selector = className.isEmpty ? nil : "\(className)/\(name)"
            case .pytest:
                suite = collected?.suite ?? nodeID.map { pytestParts($0).suite } ?? (className.isEmpty ? "pytest" : className)
                selector = nodeID
            case .gradle:
                suite = className.isEmpty ? "Gradle" : className
                let method = name.prefix { $0 != "(" && $0 != "[" }
                selector = className.isEmpty ? nil : "\(className).\(method)"
            case .ctest:
                suite = collected?.suite ?? "CTest"
                selector = name
            case .dotnet:
                return nil
            }
            let attributes = item.attributes
            let declared = attributes["file"].flatMap { file in
                attributes["line"].flatMap(Int.init).map { TestSourceLocation(path: file, line: $0) }
            }
            let preferredSource = kind == .gradle ? sourceStem(of: className) : nil
            return TestCaseResult(scope: scope, suite: suite, name: collected?.name ?? name, selector: selector,
                                  status: status, duration: attributes["time"].flatMap(TimeInterval.init), output: details,
                                  location: sourceLocation(in: details, matchingFileStem: preferredSource)
                                    ?? collected?.location ?? declared)
        }
    }

    static func trx(_ url: URL) throws -> [TestCaseResult] {
        guard let root = try TestReportXML.read(url) else { return [] }
        let definitions = Dictionary(root.elements("UnitTest").compactMap { element in
            element.attributes["id"].map { ($0, element) }
        }, uniquingKeysWith: { first, _ in first })
        return root.elements("UnitTestResult").compactMap { result in
            guard let name = result.attributes["testName"], let outcome = result.attributes["outcome"] else { return nil }
            let definition = result.attributes["testId"].flatMap { definitions[$0] }
            let method = definition?.child("TestMethod")
            let className = method?.attributes["className"] ?? ""
            let baseName = method?.attributes["name"]?.prefix(while: { $0 != "(" }).description
            let selector = baseName.flatMap { className.isEmpty ? nil : "\(className).\($0)" }
            let attributes = result.attributes
            let status: TestCaseResult.Status
            switch outcome.lowercased() {
            case "passed", "completed": status = .passed
            case "notexecuted", "skipped", "inconclusive", "pending": status = .skipped
            default: status = .failed
            }
            let output = result.child("Output")
            let error = output?.child("ErrorInfo")
            let details = joined([error?.child("Message")?.text, error?.child("StackTrace")?.text,
                                  output?.child("StdOut")?.text, output?.child("StdErr")?.text])
            return TestCaseResult(scope: method?.attributes["codeBase"] ?? definition?.attributes["storage"] ?? "",
                                  suite: className.isEmpty ? ".NET" : className, name: name, selector: selector,
                                  status: status, duration: attributes["duration"].flatMap(trxDuration),
                                  output: details, location: sourceLocation(in: details, matchingFileStem: sourceStem(of: className)))
        }
    }

    private static func trxDuration(_ value: String) -> TimeInterval? {
        let parts = value.split(separator: ":")
        guard parts.count == 3, let hours = Double(parts[0]), let minutes = Double(parts[1]),
              let seconds = Double(parts[2]) else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }

    private static func joined(_ values: [String?]) -> String {
        var seen: Set<String> = []
        return values.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n")
    }

    private static func swiftFailure(in console: String, testName: String) -> String {
        let method = testName.prefix { $0 != "(" }
        guard !method.isEmpty else { return "" }
        let lines = console.split(whereSeparator: \.isNewline)
        return lines.filter { $0.contains(method) && (sourceLocation(in: String($0)) != nil || $0.contains("failed")) }
            .prefix(8).joined(separator: "\n")
    }

    private static let sourcePattern = try! NSRegularExpression(
        pattern: #"(?im)([^\r\n]+?\.(?:swift|py|cs|java|kt|kts|cpp|cxx|cc|c|hpp|h|cmake|txt))(?::(?:line\s+)?(\d+)|\((\d+))"#
    )

    private static func sourceStem(of className: String) -> String? {
        className.split(separator: ".").last?.split(whereSeparator: { $0 == "$" || $0 == "+" }).first.map(String.init)
    }

    static func sourceLocation(in output: String, matchingFileStem stem: String? = nil) -> TestSourceLocation? {
        let range = NSRange(output.startIndex..<output.endIndex, in: output)
        var fallback: TestSourceLocation?
        for match in sourcePattern.matches(in: output, range: range) {
            guard let file = Range(match.range(at: 1), in: output),
                  let lineRange = Range(match.range(at: 2), in: output) ?? Range(match.range(at: 3), in: output),
                  let line = Int(output[lineRange]), line > 0 else { continue }
            var path = output[file].trimmingCharacters(in: .whitespaces)
            // Stack trace prefixes from .NET, XCTest, Swift Testing and the JVM.
            for prefix in [" in ", " at ", "(User source) "] {
                if let split = path.range(of: prefix, options: .backwards) { path = String(path[split.upperBound...]) }
            }
            if let paren = path.lastIndex(of: "("), !path.hasPrefix("/") && !path.contains(":\\") {
                path = String(path[path.index(after: paren)...])
            }
            path = path.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard !path.isEmpty else { continue }
            let location = TestSourceLocation(path: path, line: line)
            let normal = path.replacingOccurrences(of: "\\", with: "/")
            let name = (normal as NSString).lastPathComponent
            if stem == nil || (name as NSString).deletingPathExtension == stem { return location }
            if fallback == nil { fallback = location }
        }
        return fallback
    }
}

private final class TestReportXML: NSObject, XMLParserDelegate {
    final class Element {
        let name: String
        let attributes: [String: String]
        var text = ""
        var children: [Element] = []

        init(_ name: String, _ attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }

        func child(_ name: String) -> Element? { children.first { $0.name == name } }
        func elements(_ name: String) -> [Element] {
            children.flatMap { $0.name == name ? [$0] + $0.elements(name) : $0.elements(name) }
        }
    }

    private var stack: [Element] = []
    private var root: Element?

    static func read(_ url: URL) throws -> Element? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let parser = XMLParser(data: try FileIOGate.read(url))
        let delegate = TestReportXML()
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else {
            throw parser.parserError ?? CocoaError(.fileReadCorruptFile)
        }
        return delegate.root
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        let node = Element(name, attributes)
        if let parent = stack.last { parent.children.append(node) } else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { stack.last?.text += String(decoding: data, as: UTF8.self) }
}
