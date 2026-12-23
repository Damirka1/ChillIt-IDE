@testable import ChillItCore
import Foundation
import Testing

struct AgentMCPTests {
    /// A server with two tools that answers `add`, fails `broken` and asks the client in between.
    static let server = """
    import json, sys
    def send(m): sys.stdout.write(json.dumps(m) + "\\n"); sys.stdout.flush()
    print("starting", file=sys.stderr)
    for line in sys.stdin:
        m = json.loads(line)
        if "method" not in m or "id" not in m: continue
        name, p = m["method"], m.get("params", {})
        if name == "initialize":
            r = {"protocolVersion": p["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "t", "version": "1"}}
        elif name == "tools/list" and "cursor" not in p:
            send({"jsonrpc": "2.0", "id": "q1", "method": "roots/list"})
            r = {"tools": [{"name": "add", "description": "Adds two numbers", "inputSchema": {"type": "object", "properties": {"a": {"type": "number"}, "b": {"type": "number"}}}}], "nextCursor": "2"}
        elif name == "tools/list":
            r = {"tools": [{"name": "broken.tool", "inputSchema": {"type": "object"}}]}
        elif p["name"] == "add":
            r = {"content": [{"type": "text", "text": "sum " + str(p["arguments"]["a"] + p["arguments"]["b"])}]}
        elif p["name"] == "broken.tool":
            r = {"content": [{"type": "text", "text": "no luck"}], "isError": True}
        send({"jsonrpc": "2.0", "id": m["id"], "result": r})
    """

    @Test func readsTheUsualFile() throws {
        let text = #"{"mcpServers":{"b":{"command":"x","disabled":true},"a":{"command":"npx","args":["-y","p"],"env":{"KEY":"v-${CHILLIT_NO_SUCH}"}}}}"#
        #expect(try MCPServerConfig.read(Data(text.utf8)) == [MCPServerConfig(name: "a", command: "npx", arguments: ["-y", "p"], environment: ["KEY": "v-"])])
        #expect(try MCPServerConfig.read(Data(MCPServerConfig.example.utf8)).isEmpty)
        #expect(throws: (any Error).self) { _ = try MCPServerConfig.read(Data("{".utf8)) }
    }

    @Test(.enabled(if: ProcessRunner.locate("python3") != nil), .timeLimit(.minutes(1)))
    func callsToolsOfAServer() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("server.py")
        try FileIOGate.write(Data(Self.server.utf8), to: script)
        let hub = MCPHub()
        defer { hub.close() }
        hub.configure([MCPServerConfig(name: "my math", command: "python3", arguments: [WorkspacePaths.display(script)], environment: [:]),
                       MCPServerConfig(name: "none", command: "chillit-no-such-program", arguments: [], environment: [:]),
                       MCPServerConfig(name: "quits", command: "python3", arguments: ["-c", "import sys; sys.exit('bad key')"], environment: [:])])
        let problems = await hub.start()
        #expect(problems.count == 2 && problems.contains { $0.contains("bad key") })

        let toolbox = AgentToolbox(root: folder)
        toolbox.mcp = hub
        #expect(hub.specs.map(\.name) == ["mcp_my_math_add", "mcp_my_math_broken_tool"])
        let on = AgentPermissions(allowProcesses: true)
        let call = AgentToolCall(id: "1", name: "mcp_my_math_add", arguments: #"{"a":2,"b":3}"#)
        #expect(await toolbox.execute(call, permissions: on, offered: nil).modelText == #"{"content":"sum 5"}"#)
        #expect(await toolbox.execute(call, permissions: AgentPermissions(), offered: nil).errorCode == "PERMISSION_DENIED")
        let broken = await toolbox.execute(AgentToolCall(id: "2", name: "mcp_my_math_broken_tool", arguments: "{}"), permissions: on, offered: nil)
        #expect(!broken.ok && broken.errorMessage == "no luck")

        hub.configure([])
        #expect(hub.specs.isEmpty)
        #expect(await toolbox.execute(call, permissions: on, offered: nil).errorCode == "UNKNOWN_TOOL")
    }
}
