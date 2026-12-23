@testable import ChillItCore
import Foundation
import Testing

struct AgentStopTests {
    /// Stop ends the program's own children as well, and at once.
    @Test func stoppingEndsTheWholeProcessTree() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-stop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let processes = AgentProcesses(workspace: AgentWorkspace(root: root))
        #if os(Windows)
        let argv = ["cmd", "/c", "ping -n 60 127.0.0.1"]
        #else
        let argv = ["sh", "-c", "sleep 60; true"]
        #endif
        async let result = Task.detached { try processes.start(argv: argv, cwd: ".", timeoutMs: 60_000, background: false) }.value
        var children: [(pid: UInt32, identity: UInt64)] = []
        for _ in 0..<200 where children.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            children = processes.processIDs.first.map { root in ProcessTree(root: root).members.filter { $0.pid != root } } ?? []
        }
        #expect(!children.isEmpty)
        processes.stopAll()
        #expect(try await result["state"]?.stringValue == "stopped")
        // Without that the child would go on for a minute.
        var alive = true
        for _ in 0..<100 where alive {
            alive = children.contains { ProcessTreeSampler.counters($0.pid)?.identity == $0.identity }
            if alive { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(!alive)
    }
}
