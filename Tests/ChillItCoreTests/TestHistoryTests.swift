@testable import ChillItCore
import Foundation
import Testing

/// What changed since a test passed, with a real Git and test results made by hand.
@Suite(.enabled(if: ProcessRunner.locate("git") != nil)) struct TestHistoryTests {
    private let store: URL
    private let project: URL
    private let history: TestHistory
    private var target: TestTarget { TestTarget(kind: .pytest, directory: project, project: nil) }

    init() throws {
        store = FileManager.default.temporaryDirectory.appendingPathComponent("test-history-\(UUID())", isDirectory: true)
        project = store.appendingPathComponent("shop", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        history = TestHistory(project: project, in: store.appendingPathComponent("store"))
    }

    private func write(_ text: String, _ path: String) throws {
        let url = project.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileIOGate.write(Data(text.utf8), to: url)
    }

    private func result(_ name: String, _ status: TestCaseResult.Status) -> TestCaseResult {
        TestCaseResult(suite: "test_cart.py", name: name, selector: nil, status: status)
    }

    private func run(_ tests: [TestCaseResult], at minute: Double) throws {
        try history.queue.sync {
            let tree = try #require(history.snapshot())
            history.record(tests, of: target, tree: tree, at: Date(timeIntervalSince1970: 1_800_000_000 + minute * 60))
        }
    }

    @Test func remembersWhatBrokeATest() throws {
        defer { try? FileManager.default.removeItem(at: store) }
        try write("a = 1\r\nb = 2\r\n", "cart.py")
        try write("old", "gone.txt")
        try write("[pytest]", "pytest.ini")
        try write("secret", ".env")
        try write("cache", "node_modules/x/index.js")
        try run([result("adds", .passed), result("new", .failed)], at: 0)
        try write("a = 1\r\nb = 3\r\n", "cart.py")
        try write("rate = 5\n", "shop/налог.py")
        try write("other", ".env")
        try FileManager.default.removeItem(at: project.appendingPathComponent("gone.txt"))
        let failed = result("adds", .failed), new = result("new", .failed)
        try run([failed, new], at: 5)
        // Later edits did not break it, so they are not shown.
        try write("a = 100\r\nb = 3\r\n", "cart.py")
        try run([failed, new], at: 10)

        let changes = history.changes(of: [failed, new], in: target)
        #expect(changes[new.id] == nil, "it never passed")
        let change = try #require(changes[failed.id])
        #expect(change.passed == Date(timeIntervalSince1970: 1_800_000_000) && change.failed == Date(timeIntervalSince1970: 1_800_000_300))
        #expect(change.files.map(\.path) == ["cart.py", "gone.txt", "shop/налог.py"])
        #expect(change.files.map(\.added) == [1, 0, 1] && change.files.map(\.removed) == [1, 1, 0])
        #expect(change.files[0].diff.contains("-b = 2") && change.files[0].diff.contains("+b = 3") && !change.files[0].diff.contains("a = 100"))
        #expect(!FileManager.default.fileExists(atPath: project.appendingPathComponent(".git").path), "the project stays as it was")

        // A good run starts anew; then it fails with the same code.
        try run([result("adds", .passed)], at: 15)
        try run([failed], at: 20)
        #expect(history.changes(of: [failed], in: target)[failed.id]?.files == [])
    }

    @Test func keepsTheCodeThatTestsNeed() throws {
        defer { try? FileManager.default.removeItem(at: store) }
        let failed = result("adds", .failed)
        try write("1\n", "a.py")
        try run([result("adds", .passed)], at: 0)
        try write("2\n", "a.py")
        // A day later the code is packed, a month later forgotten.
        try run([failed], at: 2 * 24 * 60)
        #expect(history.changes(of: [failed], in: target)[failed.id]?.files.map(\.path) == ["a.py"])
        try run([result("other", .passed)], at: 40 * 24 * 60)
        #expect(history.changes(of: [failed], in: target).isEmpty)
    }

    @Test func leavesOutLargeAndIgnoredFiles() throws {
        defer { try? FileManager.default.removeItem(at: store) }
        try write("1", "a.py")
        try write("out/\n", ".gitignore")
        try write("x", "out/result.txt")
        try run([result("adds", .passed)], at: 0)
        try write(String(repeating: "x", count: TestHistory.maxFileBytes + 1), "data.bin")
        try write("y", "out/result.txt")
        // The project's own list does not name it, so it is a folder of the project.
        try write("echo", "bin/run.sh")
        let failed = result("adds", .failed)
        try run([failed], at: 1)
        #expect(history.changes(of: [failed], in: target)[failed.id]?.files.map(\.path) == ["bin/run.sh"])
    }

    @Test func saysTheTimeAsPeopleDo() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = LocalTimeZone.resolved
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 9, minute: 16)))
        // Some locales put a narrow space before AM.
        func moment(_ hours: Double) -> String { Localization.moment(now.addingTimeInterval(hours * 3600), now: now) }
        #expect(moment(-1).hasPrefix("at ") && moment(-1).contains("8:16"))
        #expect(moment(-10).hasPrefix("yesterday at ") && moment(-10).contains("11:16") || moment(-10).contains("23:16"))
        #expect(moment(-24 * 10).contains("2026") || moment(-24 * 10).contains("15"))
    }

    @Test func tellsTheAgentWhatChanged() throws {
        let failed = TestCaseResult(suite: "cart", name: "adds", selector: nil, status: .failed, output: "110 != 90")
        let file = TestHistory.File(path: "cart.py", diff: "diff --git a/cart.py b/cart.py\n-minus\n+plus\n", added: 1, removed: 1)
        let change = TestHistory.Change(passed: Date(), failed: Date(), files: [file])
        let report = TestRunReport(tests: [failed], output: "", error: nil)
        let text = AgentToolbox.describe(report, target: target, timedOut: false, changes: [failed.id: change]).modelText
        #expect(text.contains("cart.py +1 -1") && text.contains("+plus"))
        let same = TestHistory.Change(passed: Date(), failed: Date(), files: [])
        #expect(AgentToolbox.describe(report, target: target, timedOut: false, changes: [failed.id: same]).modelText.contains("with the same code"))
        #expect(!AgentToolbox.describe(report, target: target, timedOut: false).modelText.contains("passed before"))
        let prompt = TestInvestigation.prompt(for: failed, in: target, change: change)
        #expect(prompt.contains("110 != 90") && prompt.contains("```diff\ndiff --git a/cart.py b/cart.py\n-minus\n+plus\n```"))
        #expect(change.text(limit: 10).count < 20 && change.summary.hasSuffix("Then 1 file changed and it failed."))
    }
}
