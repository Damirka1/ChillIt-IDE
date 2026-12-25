@testable import ChillItCore
import Foundation
import Synchronization
import Testing

/// The agent end to end on the self-hosted models. Part of the serialized live suite: one request at a time.
extension LiveLLMTests {
    private func project(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-live-\(UUID().uuidString)")
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        return root
    }

    private func profile(_ id: String) -> AIModelProfile { Self.profile(id) }

    private func runAgent(_ profileID: String, files: [String: String], request: String, permissions: AgentPermissions,
                          images: Bool = false) async throws -> (AgentTurnResult, URL, [String]) {
        let root = try project(files)
        let config = AgentConfiguration(profile: profile(profileID), thinking: true, maxRounds: 16)
        let imageService = images ? await AgentImageService.discover(profile: config.profile) : nil
        let toolbox = AgentToolbox(root: root, images: imageService)
        let runner = AgentRunner(toolbox: toolbox, configuration: config)
        let log = Mutex<[String]>([])
        let result = await runner.run(request, permissions: permissions) { event in
            switch event {
            case .toolFinished(_, let name, let result):
                log.withLock { $0.append("\(name): \(result.ok ? "ok" : result.errorCode ?? "error")") }
            case .notice(let text):
                log.withLock { $0.append("notice: \(text)") }
            default:
                break
            }
        }
        return (result, root, log.withLock { $0 })
    }

    static let buggyProject = [
        "calc.py": "def add(a, b):\n    return a - b\n\n\ndef mul(a, b):\n    return a * b\n",
        "checks.py": "from calc import add, mul\n\nassert add(2, 3) == 5, 'add'\nassert mul(2, 3) == 6, 'mul'\nprint('all checks passed')\n"
    ]

    @Test(.enabled(if: LiveLLMTests.configured), arguments: ["qwen4-35b-a3b", "gemma4-27b-a4b"])
    func agentFixesABugAndRunsTheChecks(profileID: String) async throws {
        let (result, root, log) = try await runAgent(
            profileID, files: Self.buggyProject,
            request: "checks.py fails. Fix the bug in calc.py and run `python checks.py` to confirm.",
            permissions: AgentPermissions(mode: .changes, allowProcesses: true))
        defer { try? FileManager.default.removeItem(at: root) }
        let fixed = try String(contentsOf: root.appendingPathComponent("calc.py"), encoding: .utf8)
        #expect(result.stop == .answered, "\(result.stop) \(result.error ?? "") \(log)")
        #expect(fixed.contains("return a + b"), "\(fixed)\n\(log)")
        #expect(result.changes.contains { $0.path == "calc.py" })
        #expect(result.processes.contains { $0.exitCode == 0 }, "\(log)")
        #expect(!result.answer.isEmpty)
        print("[\(profileID)] rounds \(result.rounds): \(log)")
    }

    @Test(.enabled(if: LiveLLMTests.configured))
    func agentPlanModeDoesNotChangeFiles() async throws {
        let (result, root, log) = try await runAgent(
            "qwen4-35b-a3b", files: Self.buggyProject,
            request: "Why does checks.py fail? Explain briefly.", permissions: AgentPermissions(mode: .plan))
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(result.stop == .answered, "\(log)")
        #expect(result.changes.isEmpty)
        #expect(result.answer.lowercased().contains("add"), "\(result.answer)")
    }

    @Test(.enabled(if: LiveLLMTests.configured))
    func agentSearchesTheWeb() async throws {
        let (result, root, log) = try await runAgent(
            "qwen4-35b-a3b", files: ["README.md": "# Demo\n"],
            request: "Use web_search to find the official website of the Swift programming language and give me its URL.",
            permissions: AgentPermissions(mode: .plan, allowNetwork: true))
        defer { try? FileManager.default.removeItem(at: root) }
        print("[web] \(log)\n\(result.answer)")
        #expect(log.contains { $0.hasPrefix("web_search") }, "\(log)")
        #expect(result.answer.contains("swift.org"), "\(result.answer)\n\(log)")
    }

    @Test(.enabled(if: LiveLLMTests.configured))
    func agentGeneratesAnImage() async throws {
        let (result, root, log) = try await runAgent(
            "qwen4-35b-a3b", files: ["README.md": "# Demo\n"],
            request: "Generate a small flat icon of a snowflake and save it as assets/icon.png.",
            permissions: AgentPermissions(mode: .changes), images: true)
        defer { try? FileManager.default.removeItem(at: root) }
        print("[image] \(log)")
        let data = try Data(contentsOf: root.appendingPathComponent("assets/icon.png"))
        #expect(AgentImageService.mimeType(data) == "image/png", "\(log)")
        #expect(result.changes.contains { $0.path == "assets/icon.png" })
    }
}

extension LiveLLMTests {
    /// The value is wrong three calls away from the assertion, and the code that makes it looks right at first sight.
    static let shopProject = [
        "pytest.ini": "[pytest]\n",
        "shop/__init__.py": "",
        "shop/rates.py": "RATES = {'standard': 20, 'reduced': 5}\n\n\ndef rate(kind):\n    return RATES.get(kind.strip(), 0)\n",
        "shop/catalog.py": "ITEMS = {\n    'book': {'price': 100, 'tax': 'Reduced'},\n    'lamp': {'price': 200, 'tax': 'standard'},\n}\n\n\ndef find(name):\n    return ITEMS[name]\n",
        "shop/order.py": "from shop.catalog import find\nfrom shop.rates import rate\n\n\ndef total(names):\n    result = 0\n    for name in names:\n        item = find(name)\n        result += item['price'] + item['price'] * rate(item['tax']) // 100\n    return result\n",
        "test_order.py": "from shop.order import total\n\n\ndef test_lamp():\n    assert total(['lamp']) == 240\n\n\ndef test_both():\n    assert total(['book', 'lamp']) == 345\n"
    ]

    @Test(.enabled(if: LiveLLMTests.configured), arguments: ["qwen4-35b-a3b", "gemma4-27b-a4b"])
    func agentFindsTheCauseWithTheDebugger(profileID: String) async throws {
        let test = TestCaseResult(suite: "test_order", name: "test_both", selector: "test_order.py::test_both", status: .failed, output: "assert 340 == 345")
        let request = TestInvestigation.prompt(for: test, in: TestTarget(kind: .pytest, directory: URL(fileURLWithPath: "/p"), project: nil))
        let (result, root, log) = try await runAgent(profileID, files: Self.shopProject, request: request,
                                                     permissions: AgentPermissions(mode: .changes, allowProcesses: true))
        defer { try? FileManager.default.removeItem(at: root) }
        print("[\(profileID)] rounds \(result.rounds): \(log)\n\(result.answer)")
        #expect(result.stop == .answered, "\(result.stop) \(result.error ?? "") \(log)")
        #expect(log.contains("debug_start: ok"), "\(log)")
        let check = try ProcessRunner.run(Toolchain.python(), ["-m", "pytest", "-q"], in: root)
        #expect(check.succeeded, "\(check.stdoutText)\n\(log)")
        #expect(!result.changes.contains { $0.path.hasPrefix("test_") })
    }
}
