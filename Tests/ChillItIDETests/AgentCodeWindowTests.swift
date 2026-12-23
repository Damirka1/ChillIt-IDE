#if canImport(Network)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Synchronization
import Testing

/// The agent works with the real SourceKit-LSP and the project's real tests; only the model is scripted.
@MainActor @Suite(.serialized) struct AgentCodeWindowTests {
    private static let cart = """
    public struct Cart {
        public var prices: [Int] = []
        public init(prices: [Int]) { self.prices = prices }
        public func total() -> Int { prices.reduce(0, +) }
    }

    """

    private static func makePackage(_ folder: URL) throws {
        let files = [
            "Package.swift": """
            // swift-tools-version: 6.0
            import PackageDescription
            let package = Package(name: "Shop", targets: [.target(name: "Shop"), .testTarget(name: "ShopTests", dependencies: ["Shop"])])

            """,
            "Sources/Shop/Cart.swift": cart,
            "Sources/Shop/Receipt.swift": "public func receipt(_ cart: Cart) -> String {\n    \"Total: \\(cart.total())\"\n}\n",
            "Tests/ShopTests/CartTests.swift": """
            import Shop
            import Testing

            @Test func addsPrices() { #expect(Cart(prices: [40, 60]).total() == 100) }
            @Test func takesTheDiscountOff() { #expect(Cart(prices: [40, 60]).total(discount: 10) == 90) }

            """
        ]
        for (path, text) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    /// The snapshot id the last answer of a tool gave.
    nonisolated private static func snapshot(_ body: String) -> String {
        let body = body.components(separatedBy: #""tools":["#)[0]
        guard let at = body.range(of: "snapshot_id", options: .backwards) else { return "" }
        return String(body[at.upperBound...].drop { !$0.isLetter && !$0.isNumber }.prefix { $0.isLetter || $0.isNumber })
    }

    @Test(.timeLimit(.minutes(5)), .enabled(if: ProcessRunner.locate("sourcekit-lsp") != nil))
    func seesUsagesErrorsAndTests() throws {
        guard let project = try WindowProject(Self.makePackage) else { return }
        defer { project.close() }
        let step = Mutex(0), bodies = Mutex<[String]>([])
        let old = "    public func total() -> Int { prices.reduce(0, +) }"
        let server = try FakeAI { body in
            guard body.contains(#""tools":"#) else { return [FakeAI.text("{}")] }
            bodies.withLock { $0.append(body) }
            let path: JSONValue = "Sources/Shop/Cart.swift"
            func replace(_ from: String, _ to: String) -> JSONValue {
                FakeAI.call("replace_text", ["path": path, "snapshot_id": .string(Self.snapshot(body)), "old_text": .string(from), "new_text": .string(to)])
            }
            let bad = "    public func total(discount: Int = 0) -> Int { prices.reduce(0, +) - discont }"
            switch step.withLock({ $0 += 1; return $0 }) {
            case 1: return [FakeAI.text("I will look at who uses `total` first."), FakeAI.call("find_usages", ["path": path, "line": 4, "symbol": "total"])]
            case 2: return [FakeAI.call("go_to_definition", ["path": "Sources/Shop/Receipt.swift", "line": 2, "symbol": "cart.total"])]
            case 3: return [FakeAI.call("read_file", ["path": path])]
            case 4: return [replace(old, bad)]
            case 5: return [FakeAI.text("`total` takes a discount now.")]
            case 6: return [replace("discont", "discount")]
            case 7: return [FakeAI.call("get_problems", [:])]
            case 8: return [FakeAI.text("The typo is fixed.")]
            case 9: return [FakeAI.call("run_tests", ["filter": "takesTheDiscountOff"])]
            default: return [FakeAI.text("Done: `Cart.total(discount:)` takes the discount off, `receipt` still works without it, and the test passes.")]
            }
        }
        let window = project.window, pane = window.rightPanel.aiPane
        ChatLibraryTests.use(server, agent: true, in: project)
        window.settings.ai.agentAllowProcesses = true
        pane.syncSettings(window.settings.ai)
        window.showRightTool(.ai)
        pane.sendPrompt("Let Cart.total take a discount")
        // The tests take a while: what the agent did so far is on the screen.
        project.expect(project.run(until: { step.withLock { $0 } == 9 }, limit: 120))
        _ = project.run(until: { false }, limit: 1)
        project.harness.shot("agent-code-steps")
        let isDone = project.run(until: { !pane.isStreaming }, limit: 240)
        project.expect(isDone)
        project.steps()
        project.harness.shot("agent-code")
        let sent = bodies.withLock { $0 }
        try #require(sent.count == 10)

        #expect(sent[1].contains("Receipt.swift") && sent[1].contains("CartTests.swift"))
        #expect(sent[2].contains("definitions") && sent[2].contains("public func total() -> Int"))
        // The answer waits until the error is fixed and the tests have run.
        #expect(sent[5].contains("finds errors in files you changed") && sent[5].contains("Cart.swift:4: ") && sent[5].contains("discont"))
        #expect(sent[7].contains(#"\"errors\":0"#))
        #expect(sent[8].contains("ran nothing to check it"))
        #expect(sent[9].contains(#"\"passed\":1"#) && sent[9].contains(#"\"failed\":0"#))
        project.expect(project.read("Sources/Shop/Cart.swift")?.contains("- discount }") == true)
        project.expect(pane.chat.entries.last?.error == nil)
    }
}
#endif
