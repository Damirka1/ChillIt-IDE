#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

@MainActor @Suite(.serialized, .enabled(if: ProcessRunner.locate("python3") != nil))
struct HTTPWindowTests {
    private static let server = """
    import http.server, json, sys
    class H(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"]))
            out = json.dumps({"path": self.path, "token": self.headers["Authorization"], "got": json.loads(body)}).encode()
            self.send_response(201); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(out))); self.end_headers(); self.wfile.write(out)
        def log_message(self, *a): pass
    s = http.server.HTTPServer(("127.0.0.1", 0), H)
    open(sys.argv[1], "w").write(str(s.server_port)); s.serve_forever()
    """

    @Test(.timeLimit(.minutes(2))) func sendsARequestFromAFile() throws {
        let port = FileManager.default.temporaryDirectory.appendingPathComponent("port-\(UUID())")
        let process = Process()
        process.executableURL = ProcessRunner.locate("python3")
        process.arguments = ["-c", Self.server, port.path]
        try process.run()
        defer { process.terminate(); try? FileManager.default.removeItem(at: port) }
        let deadline = Date().addingTimeInterval(20)
        while (try? String(contentsOf: port, encoding: .utf8))?.isEmpty ?? true, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        let number = try String(contentsOf: port, encoding: .utf8)
        let text = "@base = http://127.0.0.1:{{port}}\n\n### Add a product\nPOST {{base}}/goods\nContent-Type: application/json\nAuthorization: Bearer {{token}}\n\n{\n  \"name\": \"tea\",\n  \"price\": 10\n}\n\n### Read it\nGET {{base}}/goods/1\nAccept: application/json\n"
        guard let project = try WindowProject({ folder in
            try Data(text.utf8).write(to: folder.appendingPathComponent("shop.http"))
            try Data(#"{"local":{"port":"\#(number)","token":"secret"}}"#.utf8).write(to: folder.appendingPathComponent("http-client.env.json"))
        }) else { return }
        defer { project.close() }
        let editor = try project.show("shop.http"), pane = project.window.httpPane
        project.steps()
        let icons = editor.gutterIcons.keys.sorted()
        #expect(icons == [3, 13])
        editor.onGutterIconClick?(3, "http", false, .zero)
        let isRefused = project.run(until: { !pane.isSending })
        #expect(isRefused)
        let reason = project.texts(in: pane).contains { $0.contains("has no value") }
        #expect(reason)

        try project.click("No environment", in: pane)
        try project.click("local")
        editor.onGutterIconClick?(3, "http", false, .zero)
        let isAnswered = project.run(until: { pane.response != nil })
        #expect(isAnswered)
        project.steps()
        project.harness.shot("http")
        let status = pane.response?.status, body = pane.content.text
        #expect(status == 201 && body.contains("\"token\": \"Bearer secret\"") && body.contains("\"price\": 10"))
        try project.click("Headers", in: pane)
        let headers = pane.content.text
        #expect(headers.contains("Content-Type: application/json"))
    }
}
#endif
