import Foundation

/// A test function or test suite detected in a source file for gutter run/status icons.
public struct DetectedTestSymbol: Sendable, Equatable {
    public let line: Int
    public let name: String
    public let suite: String?
    public let isSuite: Bool
    /// Filter string passed to `TestAction.runFilter(...)`.
    public let filter: String

    public init(line: Int, name: String, suite: String?, isSuite: Bool, filter: String) {
        self.line = line
        self.name = name
        self.suite = suite
        self.isSuite = isSuite
        self.filter = filter
    }
}

/// Detects test functions/classes across supported ecosystems (Swift XCTest/swift-testing,
/// .NET xUnit/NUnit/MSTest, JUnit/Kotlin, pytest, Jest/Vitest, GoogleTest/CTest) and matches
/// them against `TestCaseResult`s.
public enum TestGutterDetector {
    public static func detect(lines: [String], language: SourceLanguage, fileName: String = "") -> [DetectedTestSymbol] {
        guard !lines.isEmpty else { return [] }
        switch language {
        case .swift:
            return detectSwift(lines: lines)
        case .csharp:
            return detectCSharp(lines: lines)
        case .java, .kotlin:
            return detectJVM(lines: lines, isKotlin: language == .kotlin)
        case .python:
            return detectPython(lines: lines)
        case .javascript, .typescript:
            return detectJavaScript(lines: lines)
        case .cpp:
            return detectCpp(lines: lines)
        default:
            return []
        }
    }

    /// Resolves the aggregate status of a detected test or suite from the latest test results.
    public static func status(for symbol: DetectedTestSymbol, in results: [TestCaseResult]) -> TestCaseResult.Status? {
        let matched = matchingResults(for: symbol, in: results)
        guard !matched.isEmpty else { return nil }
        if matched.contains(where: { $0.status == .failed }) { return .failed }
        if matched.contains(where: { $0.status == .passed }) { return .passed }
        if matched.contains(where: { $0.status == .skipped }) { return .skipped }
        return .notRun
    }

    /// Returns all `TestCaseResult`s corresponding to `symbol`.
    public static func matchingResults(for symbol: DetectedTestSymbol, in results: [TestCaseResult]) -> [TestCaseResult] {
        results.filter { result in
            if symbol.isSuite {
                return suiteMatches(result.suite, expected: symbol.name)
            }
            let nameMatch = result.name == symbol.name
                || result.name == "\(symbol.name)()"
                || result.name.hasPrefix("\(symbol.name)(")
            guard nameMatch else { return false }
            if let suite = symbol.suite, !suite.isEmpty {
                return suiteMatches(result.suite, expected: suite)
            }
            return true
        }
    }

    /// Extracts a 0-based assertion failure line inside `fileName` from a test's failure output, if present.
    public static func extractFailureLine(from output: String, fileName: String) -> Int? {
        guard !output.isEmpty, !fileName.isEmpty else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: fileName)
        let patterns = [
            "\(escaped):(\\d+)",
            "\(escaped)\\((\\d+)\\)",
            "line (\\d+)"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = output as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let match = regex.firstMatch(in: output, range: range), match.numberOfRanges > 1 {
                let numStr = ns.substring(with: match.range(at: 1))
                if let oneBased = Int(numStr), oneBased > 0 {
                    return oneBased - 1
                }
            }
        }
        return nil
    }

    /// First non-empty diagnostic line from failure output, trimmed for inline display.
    public static func failureSummary(from output: String, maxLength: Int = 120) -> String {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let meaningful = lines.first { line in
            !line.isEmpty && !line.hasPrefix("at ") && !line.hasPrefix("Stack Trace")
        } ?? lines.first { !$0.isEmpty } ?? "Test failed"
        guard meaningful.count > maxLength else { return meaningful }
        return String(meaningful.prefix(maxLength - 1)) + "…"
    }

    private static func suiteMatches(_ actual: String, expected: String) -> Bool {
        if actual == expected { return true }
        if actual.hasSuffix(".\(expected)") || actual.hasSuffix("/\(expected)") || actual.hasSuffix("::\(expected)") {
            return true
        }
        return false
    }

    // MARK: - Language detectors

    private static func detectSwift(lines: [String]) -> [DetectedTestSymbol] {
        var result: [DetectedTestSymbol] = []
        var currentSuite: String?
        var inXCTestSuite = false
        var pendingSuiteAttr = false
        var pendingTestAttr = false

        for (idx, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            if trimmed.hasPrefix("@Suite") {
                pendingSuiteAttr = true
                if let name = extractTypeName(from: trimmed) {
                    currentSuite = name
                    inXCTestSuite = trimmed.contains("XCTestCase")
                    result.append(DetectedTestSymbol(line: idx, name: name, suite: nil, isSuite: true, filter: name))
                    pendingSuiteAttr = false
                }
                continue
            }
            if trimmed.hasPrefix("@Test") {
                pendingTestAttr = true
                if let fn = extractSwiftFuncName(from: trimmed) {
                    let filter = currentSuite.map { "\($0).\(fn)" } ?? fn
                    result.append(DetectedTestSymbol(line: idx, name: fn, suite: currentSuite, isSuite: false, filter: filter))
                    pendingTestAttr = false
                }
                continue
            }
            if let typeName = extractTypeName(from: trimmed) {
                let isXC = trimmed.contains("XCTestCase")
                if pendingSuiteAttr || isXC {
                    currentSuite = typeName
                    inXCTestSuite = isXC
                    result.append(DetectedTestSymbol(line: idx, name: typeName, suite: nil, isSuite: true, filter: typeName))
                } else {
                    currentSuite = typeName
                    inXCTestSuite = false
                }
                pendingSuiteAttr = false
                pendingTestAttr = false
                continue
            }
            if let fn = extractSwiftFuncName(from: trimmed) {
                if pendingTestAttr || (inXCTestSuite && fn.hasPrefix("test")) {
                    let filter = currentSuite.map { "\($0).\(fn)" } ?? fn
                    result.append(DetectedTestSymbol(line: idx, name: fn, suite: currentSuite, isSuite: false, filter: filter))
                }
                pendingTestAttr = false
            } else if !trimmed.isEmpty && !trimmed.hasPrefix("@") {
                pendingTestAttr = false
                pendingSuiteAttr = false
            }
        }
        return result
    }

    private static func detectCSharp(lines: [String]) -> [DetectedTestSymbol] {
        var result: [DetectedTestSymbol] = []
        var currentClass: String?
        var pendingTestAttr = false
        var pendingClassAttr = false
        let testAttrs = ["[Fact", "[Theory", "[Test]", "[Test(", "[TestMethod", "[TestCase"]
        let classAttrs = ["[TestClass", "[TestFixture"]

        for (idx, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            if classAttrs.contains(where: { trimmed.contains($0) }) {
                pendingClassAttr = true
                continue
            }
            if testAttrs.contains(where: { trimmed.contains($0) }) {
                pendingTestAttr = true
                continue
            }
            if let cls = extractRegexGroup(trimmed, pattern: #"\bclass\s+([A-Za-z_][A-Za-z0-9_]*)"#) {
                currentClass = cls
                if pendingClassAttr {
                    result.append(DetectedTestSymbol(line: idx, name: cls, suite: nil, isSuite: true, filter: cls))
                }
                pendingClassAttr = false
                pendingTestAttr = false
                continue
            }
            if pendingTestAttr {
                if trimmed.hasPrefix("[") { continue }
                if let method = extractRegexGroup(trimmed, pattern: #"([A-Za-z_][A-Za-z0-9_]*)\s*(?:<[^>]+>)?\s*\("#) {
                    let filter = currentClass.map { "\($0).\(method)" } ?? method
                    result.append(DetectedTestSymbol(line: idx, name: method, suite: currentClass, isSuite: false, filter: filter))
                    pendingTestAttr = false
                } else if !trimmed.isEmpty {
                    pendingTestAttr = false
                }
            }
        }
        return result
    }

    private static func detectJVM(lines: [String], isKotlin: Bool) -> [DetectedTestSymbol] {
        var result: [DetectedTestSymbol] = []
        var currentClass: String?
        var pendingTestAttr = false

        for (idx, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            if trimmed.hasPrefix("@Test") || trimmed.hasPrefix("@ParameterizedTest") || trimmed.hasPrefix("@RepeatedTest") {
                pendingTestAttr = true
                if isKotlin, let fn = extractRegexGroup(trimmed, pattern: #"\bfun\s+(`[^`]+`|[A-Za-z_][A-Za-z0-9_]*)"#) {
                    let clean = fn.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
                    let filter = currentClass.map { "\($0).\(clean)" } ?? clean
                    result.append(DetectedTestSymbol(line: idx, name: clean, suite: currentClass, isSuite: false, filter: filter))
                    pendingTestAttr = false
                }
                continue
            }
            if let cls = extractRegexGroup(trimmed, pattern: #"\bclass\s+([A-Za-z_][A-Za-z0-9_]*)"#) {
                currentClass = cls
                pendingTestAttr = false
                continue
            }
            if pendingTestAttr {
                if trimmed.hasPrefix("@") { continue }
                let pattern = isKotlin
                    ? #"\bfun\s+(`[^`]+`|[A-Za-z_][A-Za-z0-9_]*)"#
                    : #"([A-Za-z_][A-Za-z0-9_]*)\s*\("#
                if let method = extractRegexGroup(trimmed, pattern: pattern) {
                    let clean = method.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
                    let filter = currentClass.map { "\($0).\(clean)" } ?? clean
                    result.append(DetectedTestSymbol(line: idx, name: clean, suite: currentClass, isSuite: false, filter: filter))
                    pendingTestAttr = false
                } else if !trimmed.isEmpty {
                    pendingTestAttr = false
                }
            }
        }
        return result
    }

    private static func detectPython(lines: [String]) -> [DetectedTestSymbol] {
        var result: [DetectedTestSymbol] = []
        var currentClass: (name: String, indent: Int)?

        for (idx, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = raw.prefix(while: { $0 == " " || $0 == "\t" }).count
            if let cls = currentClass, indent <= cls.indent { currentClass = nil }

            if let clsName = extractRegexGroup(trimmed, pattern: #"^class\s+(Test[A-Za-z0-9_]*)\b"#) {
                currentClass = (clsName, indent)
                result.append(DetectedTestSymbol(line: idx, name: clsName, suite: nil, isSuite: true, filter: clsName))
                continue
            }
            if let fnName = extractRegexGroup(trimmed, pattern: #"^(?:async\s+)?def\s+(test_[A-Za-z0-9_]*)\s*\("#) {
                let suite = currentClass?.name
                let filter = suite.map { "\($0) and \(fnName)" } ?? fnName
                result.append(DetectedTestSymbol(line: idx, name: fnName, suite: suite, isSuite: false, filter: filter))
            }
        }
        return result
    }

    private static func detectJavaScript(lines: [String]) -> [DetectedTestSymbol] {
        var result: [DetectedTestSymbol] = []
        var currentSuite: String?
        for (idx, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            if let name = extractRegexGroup(trimmed, pattern: #"^describe(?:\.(?:only|skip))?\(\s*["'`]([^"'`]+)["'`]"#) {
                currentSuite = name
                result.append(DetectedTestSymbol(line: idx, name: name, suite: nil, isSuite: true, filter: name))
            } else if let name = extractRegexGroup(trimmed, pattern: #"^(?:test|it)(?:\.(?:only|skip))?\(\s*["'`]([^"'`]+)["'`]"#) {
                result.append(DetectedTestSymbol(line: idx, name: name, suite: currentSuite, isSuite: false, filter: name))
            }
        }
        return result
    }

    private static func detectCpp(lines: [String]) -> [DetectedTestSymbol] {
        var result: [DetectedTestSymbol] = []
        guard let regex = try? NSRegularExpression(pattern: #"^\s*TEST(?:_F|_P)?\(\s*([A-Za-z_][A-Za-z0-9_]*)\s*,\s*([A-Za-z_][A-Za-z0-9_]*)\s*\)"#) else {
            return []
        }
        for (idx, raw) in lines.enumerated() {
            let ns = raw as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let match = regex.firstMatch(in: raw, range: range), match.numberOfRanges >= 3 {
                let suite = ns.substring(with: match.range(at: 1))
                let name = ns.substring(with: match.range(at: 2))
                result.append(DetectedTestSymbol(line: idx, name: name, suite: suite, isSuite: false, filter: "\(suite).\(name)"))
            }
        }
        return result
    }

    private static func extractTypeName(from line: String) -> String? {
        extractRegexGroup(line, pattern: #"\b(?:struct|class|actor|enum)\s+([A-Za-z_][A-Za-z0-9_]*)"#)
    }

    private static func extractSwiftFuncName(from line: String) -> String? {
        extractRegexGroup(line, pattern: #"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*\("#)
    }

    private static func extractRegexGroup(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }
}
