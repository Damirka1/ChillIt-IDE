@testable import ChillItCore
import Foundation
import Testing

@Suite struct AppUpdateTests {
    @Test func comparesVersionsAsNumbers() throws {
        let nine = try #require(AppVersion("0.9.9")), ten = try #require(AppVersion("0.9.10\n"))
        let next = try #require(AppVersion("0.10.0"))
        #expect(nine < ten)
        #expect(ten < next)
        #expect(ten.description == "0.9.10")
        for text in ["", "0.9", "0.9.x", "v0.9.1", "0..1", "0.9.1.2", "-1.0.0"] { #expect(AppVersion(text) == nil) }
    }

    @Test func hashesInParts() {
        let data = Data((0..<1000).map { UInt8($0 % 251) })
        for size in [1, 63, 64, 65, 999] {
            var hash = SHA256Hash()
            for start in stride(from: 0, to: data.count, by: size) { hash.update(data[start..<min(start + size, data.count)]) }
            #expect(hash.hex() == LocalHistoryStore.sha256Hex(data))
        }
        #expect(LocalHistoryStore.sha256Hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(LocalHistoryStore.sha256Hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    private func answer(version: String = "0.9.2", host: String = "dl.damirka.space", name: String = "ChillIt-0.9.2-arm64.dmg") -> Data {
        Data("""
        {"version": "\(version)", "date": "2026-12-24", "page": "https://github.com/Damirka1/ChillIt-IDE/releases/tag/v0.9.2", "notes": "",
         "files": {"macos-arm64": {"name": "\(name)", "url": "https://\(host)/ide/0.9.2/a.dmg", "size": 5, "sha256": "\(String(repeating: "a", count: 64))"}}}
        """.utf8)
    }

    @Test func readsTheLatestRelease() throws {
        let release = try #require(AppRelease(answer()))
        #expect(release.version.description == "0.9.2")
        #expect(release.files[AppUpdate.Package.disk.rawValue]?.size == 5)
    }

    @Test func refusesFilesOfOtherPlaces() {
        #expect(AppRelease(answer(host: "example.com")) == nil)
        #expect(AppRelease(answer(name: "../../a.dmg")) == nil)
        #expect(AppRelease(answer(version: "latest")) == nil)
        #expect(AppRelease(Data("<html>".utf8)) == nil)
    }

    #if os(macOS)
    /// Sends at most `limit` bytes per connection. /range goes on where asked, /whole always starts from the beginning
    /// and has no limit the second time, /missing has nothing.
    private static let server = """
    import http.server, sys
    data = bytes(i % 251 for i in range(300000)); asked = []
    class H(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_GET(self):
            part = self.headers.get("Range"); asked.append(part)
            if self.path == "/missing": self.send_response(404); self.end_headers(); return
            start = int(part[6:-1]) if part and self.path == "/range" else 0
            self.send_response(206 if start else 200)
            if start: self.send_header("Content-Range", f"bytes {start}-{len(data) - 1}/{len(data)}")
            self.send_header("Content-Length", str(len(data) - start)); self.end_headers()
            end = len(data) if self.path == "/whole" and part else start + 120000
            self.wfile.write(data[start:end])
    s = http.server.HTTPServer(("127.0.0.1", 0), H)
    open(sys.argv[1], "w").write(str(s.server_port)); s.serve_forever()
    """

    private func withServer(_ body: (URL, URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ChillItUpdate-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let port = folder.appendingPathComponent("port"), process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", Self.server, port.path]
        try FileIOGate.start(process)
        defer { process.terminate() }
        for _ in 0..<200 where (try? String(contentsOf: port, encoding: .utf8))?.isEmpty != false { try await Task.sleep(for: .milliseconds(50)) }
        let number = try String(contentsOf: port, encoding: .utf8)
        try await body(#require(URL(string: "http://127.0.0.1:\(number)")), folder.appendingPathComponent("files"))
    }

    private let content = Data((0..<300_000).map { UInt8($0 % 251) })
    private func file(_ base: URL, _ path: String, sha256: String? = nil) -> AppRelease.File {
        .init(name: "a.dmg", url: base.appendingPathComponent(path), size: Int64(content.count), sha256: sha256 ?? LocalHistoryStore.sha256Hex(content))
    }

    @Test(arguments: ["range", "whole"]) func goesOnAfterABrokenConnection(_ path: String) async throws {
        try await withServer { base, folder in
            let url = try await AppUpdate.download(file(base, path), to: folder) { _ in }
            let saved = try Data(contentsOf: url), names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(saved == content)
            #expect(names == ["a.dmg"])
            // The second time nothing is asked: this address has no file.
            let again = try await AppUpdate.download(file(base, "missing"), to: folder) { _ in }
            #expect(again == url)
        }
    }

    @Test func keepsNoDamagedFile() async throws {
        try await withServer { base, folder in
            await #expect(throws: AppUpdateError.self) {
                _ = try await AppUpdate.download(file(base, "range", sha256: String(repeating: "0", count: 64)), to: folder) { _ in }
            }
            await #expect(throws: AppUpdateError.self) { _ = try await AppUpdate.download(file(base, "missing"), to: folder) { _ in } }
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(names.isEmpty)
        }
    }
    #endif
}
