@testable import ChillItCore
import Foundation
import Synchronization
import Testing

struct LanguageServerTests {
    @Test func metadataLinksPreserveEscapesAndPreferNameRange() throws {
        let name: JSONValue = ["start": ["line": 1, "character": 6], "end": ["line": 1, "character": 9]]
        let item: JSONValue = [
            "targetUri": "csharp:/D:/My App/Lib%20A/decompiled/Foo.cs",
            "targetSelectionRange": name,
            "targetRange": ["start": ["line": 0, "character": 0], "end": ["line": 3, "character": 0]]
        ]
        let target = try #require(MetadataSource.Target(item))
        #expect(target.uri == "csharp:/D:/My%20App/Lib%20A/decompiled/Foo.cs")
        #expect(target.range.startLine == 1)
        #expect(LSPLocation.parse(item) == nil)
        #expect(MetadataSource.Target(["uri": "https://example.org/Foo.cs", "range": name]) == nil)
        #expect(MetadataSource(target: target, response: .null) == nil)
        let source = try #require(MetadataSource(target: target, response: [
            "source": "// Foo\r\nclass Foo {}", "assemblyName": "Lib", "symbolName": "Foo"
        ]))
        #expect(source.text == "// Foo\nclass Foo {}")
    }

    @Test func usageCountsExcludeDeclarationAndDuplicateLocations() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("My File.cs")
        let uri = LSPText.uri(for: file)
        let symbol = LSPSymbol(name: "Run", detail: nil, kind: 6, line: 3, character: 4, depth: 0)
        let declaration: JSONValue = ["uri": .string(uri), "range": ["start": ["line": 3, "character": 4]]]
        let call: JSONValue = ["uri": .string(uri), "range": ["start": ["line": 5, "character": 6]]]
        let response: JSONValue = [declaration, call, call]
        let locations = try #require(symbol.usageLocations(response, in: file))
        #expect(locations.map(\.line) == [5])
        #expect(symbol.usageLocations(.null, in: file) == [])
        #expect(symbol.usageLocations(.string("error"), in: file) == nil)
    }

    @Test func csharpWorkspaceSelectsOnlyOwningSolution() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("src/My App", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = app.appendingPathComponent("Employee.cs")
        #expect(!CSharpWorkspace.resolve(file: file, workspace: root).hasProject)
        try Data().write(to: app.appendingPathComponent("App.csproj"))
        #expect(CSharpWorkspace.resolve(file: file, workspace: root).hasProject)
        func resolve() -> CSharpWorkspace { .resolve(file: file, workspace: root) }
        try Data(#"<Project Path="Other.csproj" />"#.utf8).write(to: root.appendingPathComponent("Other.slnx"))
        #expect(WorkspacePaths.display(resolve().root) == WorkspacePaths.display(app))
        let xml = root.appendingPathComponent("Work.slnx")
        try Data(#"<Solution><Project Path="src/My App/App.csproj" /></Solution>"#.utf8).write(to: xml)
        #expect(resolve().solution == "Work.slnx")
        #expect(WorkspacePaths.display(resolve().root) == WorkspacePaths.display(root))
        #expect(CSharpWorkspace.resolve(file: file, workspace: app).solution == nil)
        try Data(#"Project("id") = "App", "src\My App\App.csproj", "id""#.utf8)
            .write(to: root.appendingPathComponent("Work.sln"))
        #expect(resolve().solution == nil)
        try FileManager.default.removeItem(at: xml)
        #expect(resolve().solution == "Work.sln")
    }

    @Test func tailwindCompanions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!LanguageServerCatalog.usesTailwind(root))
        try Data(#"{"devDependencies":{"tailwindcss":"4"}}"#.utf8).write(to: root.appendingPathComponent("package.json"))
        #expect(LanguageServerCatalog.companions(for: .html, root: root).count == 1)
        #expect(LanguageServerCatalog.companions(for: .python, root: root).isEmpty)
    }

    @Test
    func framesSurviveArbitraryChunks() {
        let a = LSPFraming.frame(Data(#"{"id":1}"#.utf8))
        let b = LSPFraming.frame(Data(#"{"method":"x","params":"привет"}"#.utf8))
        let stream = a + b
        var decoder = LSPFrameDecoder()
        var bodies: [Data] = []
        // Feed one byte at a time.
        for byte in stream { bodies += decoder.append(Data([byte])) }
        #expect(bodies.map { String(decoding: $0, as: UTF8.self) } == [#"{"id":1}"#, #"{"method":"x","params":"привет"}"#])
    }

    @Test
    func jsonRoundTrip() {
        let value: JSONValue = ["a": 1, "b": [true, nil, "x"], "c": ["d": 2.5]]
        #expect(JSONValue.decode(value.encoded()) == value)
        #expect(value["b"]?[2]?.stringValue == "x")
        #expect(value["a"]?.intValue == 1)
    }

    @Test
    func convertsUTF16Positions() {
        let line = "let 🙂 = \"ё\""
        #expect(LSPText.utf16Offset(ofColumn: 5, in: line) == 6)   // the emoji is two UTF-16 units
        #expect(LSPText.column(ofUTF16Offset: 6, in: line) == 5)
        #expect(LSPText.column(ofUTF16Offset: 100, in: line) == line.count)
    }

    @Test
    func buildsAndParsesFileURIs() {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("My Project/main.swift")
        let uri = LSPText.uri(for: url)
        #expect(uri.hasPrefix("file:///"))
        #if os(Windows)
        #expect(!uri.hasPrefix("file:///" + String(WorkspacePaths.display(url).prefix(1)) + "%3A"))
        #endif
        #expect(uri.contains("My%20Project/main.swift"))
        #expect(LSPText.url(forURI: uri).map(WorkspacePaths.display) == WorkspacePaths.display(url))
    }

    @Test
    func stripsSnippetPlaceholders() {
        #expect(CodeSnippet("print(${1:items})$0").text == "print(items)")
    }

    @Test func completionsBringTheirImports() throws {
        let item = try #require(LSPCompletionItem.parse([
            "label": "readFile",
            "textEdit": ["newText": "readFile", "range": ["start": ["line": 2, "character": 4], "end": ["line": 2, "character": 6]]],
            "additionalTextEdits": [["newText": "import { readFile } from 'fs';\n",
                                     "range": ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 0]]]]
        ]))
        #expect(item.start?.line == 2 && item.start?.character == 4)
        let lines = ["// 😀", "", "    readFile(x)", "end"]
        let result = try #require(LSPTextEdit.apply(item.additionalEdits, to: lines, keeping: (2, 12)))
        #expect(result.text == "import { readFile } from 'fs';\n// 😀\n\n    readFile(x)\nend")
        #expect(result.line == 3 && result.column == 12)

        // An edit of the same line moves the caret, one after the caret is refused.
        func edit(_ line: Int, _ from: Int, _ to: Int, _ text: String) -> LSPTextEdit {
            LSPTextEdit(range: LSPRange(startLine: line, startCharacter: from, endLine: line, endCharacter: to), newText: text)
        }
        let same = try #require(LSPTextEdit.apply([edit(0, 0, 0, "await ")], to: ["😀.go"], keeping: (0, 4)))
        #expect(same.text == "await 😀.go" && same.line == 0 && same.column == 10)
        #expect(LSPTextEdit.apply([edit(3, 0, 0, "x")], to: lines, keeping: (2, 12)) == nil)
        #expect(LSPTextEdit.apply([], to: lines, keeping: (2, 12)) == nil)
    }

    /// Whoever waits for an answer of a server that crashed hears about it.
    @Test func requestsFailWhenTheServerEnds() throws {
        #if os(Windows)
        let command = ["cmd", "/c", "ping -n 2 127.0.0.1 >nul & exit 3"]
        #else
        let command = ["sh", "-c", "sleep 1; exit 3"]
        #endif
        let folder = FileManager.default.temporaryDirectory
        let client = LanguageServerClient(name: "Crashing", command: command, root: folder)
        let events = Mutex<[String]>([])
        let answered = DispatchSemaphore(value: 0)
        client.onExit = { message in events.withLock { $0.append(message) } }
        try client.start()
        for _ in 0..<2 {
            // The first one waits for the server, the second is sent after its end.
            client.rename(folder.appendingPathComponent("a.c"), line: 0, character: 0, newName: "b") { result in
                if case .failure(let error) = result { events.withLock { $0.append(error.message) } }
                answered.signal()
            }
            #expect(answered.wait(timeout: .now() + 20) == .success)
        }
        #expect(events.withLock { $0 } == ["Crashing stopped (exit code 3).", "Crashing is not running.", "Crashing is not running."])
    }

    /// A completed name of another file comes with its `#include`.
    @Test(.enabled(if: ProcessRunner.locate("clangd") != nil))
    func clangdAddsTheIncludeOfACompletion() throws {
        let made = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lsp-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: made) }
        // The temporary folder of Windows can be a short path (USERNA~1); clangd knows the header by its long one and adds no include.
        let folder = made.resolvingSymlinksInPath()
        let header = folder.appendingPathComponent("brew.h"), file = folder.appendingPathComponent("main.c")
        let declaration = "#pragma once\nint brew_coffee(void);\n", lines = ["int main(void) {", "    return brew_c", "}", ""]
        try FileIOGate.write(Data(declaration.utf8), to: header)
        try FileIOGate.write(Data(lines.joined(separator: "\n").utf8), to: file)
        let client = LanguageServerClient(name: "clangd", command: ["clangd"], root: folder)
        try client.start()
        defer { client.stop() }
        client.open(header, languageID: "c", text: declaration)
        client.open(file, languageID: "c", text: lines.joined(separator: "\n"))
        // The header has to be parsed before other files hear about its names.
        let found = Mutex<LSPCompletionItem?>(nil)
        for _ in 0..<60 where found.withLock({ $0 == nil }) {
            let answered = DispatchSemaphore(value: 0)
            client.completion(file, line: 1, character: 17) { items in
                found.withLock { $0 = items.first { $0.insertText.hasPrefix("brew_coffee") && !$0.additionalEdits.isEmpty } }
                answered.signal()
            }
            #expect(answered.wait(timeout: .now() + 30) == .success)
            if found.withLock({ $0 == nil }) { Thread.sleep(forTimeInterval: 0.5) }
        }
        let item = try #require(found.withLock { $0 })
        #expect(item.start?.line == 1 && item.start?.character == 11)
        let result = try #require(LSPTextEdit.apply(item.additionalEdits, to: lines, keeping: (1, 17)))
        #expect(result.text.hasPrefix("#include \"brew.h\"\n"))
        #expect(result.text.split(separator: "\n", omittingEmptySubsequences: false)[result.line] == "    return brew_c")
        #expect(result.column == 17)
    }

    /// End to end against a real server: diagnostics, completion and definition.
    @Test(.enabled(if: ProcessRunner.locate("clangd") != nil))
    func clangdReportsDiagnosticsCompletesAndFindsDefinitions() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lsp-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("main.c")
        let text = "int counter_total = 1;\nint main(void) {\n    return counter_tot + missing;\n}\n"
        try FileIOGate.write(Data(text.utf8), to: file)

        let client = LanguageServerClient(name: "clangd", command: ["clangd"], root: folder)
        let diagnostics = Mutex<[LSPDiagnostic]>([])
        let gotDiagnostics = DispatchSemaphore(value: 0)
        client.onDiagnostics = { url, items in
            guard url.lastPathComponent == "main.c", !items.isEmpty else { return }
            diagnostics.withLock { $0 = items }
            gotDiagnostics.signal()
        }
        try client.start()
        client.open(file, languageID: "c", text: text)
        #expect(gotDiagnostics.wait(timeout: .now() + 30) == .success)
        let found = diagnostics.withLock { $0 }
        #expect(found.contains { $0.line == 2 && $0.severity == .error && $0.message.contains("missing") })

        let items = Mutex<[LSPCompletionItem]>([])
        let gotCompletion = DispatchSemaphore(value: 0)
        client.completion(file, line: 2, character: 22) { result in
            items.withLock { $0 = result }
            gotCompletion.signal()
        }
        #expect(gotCompletion.wait(timeout: .now() + 30) == .success)
        #expect(items.withLock { $0 }.contains { $0.insertText.contains("counter_total") })

        let locations = Mutex<[LSPLocation]>([])
        let gotDefinition = DispatchSemaphore(value: 0)
        let fixed = "int counter_total = 1;\nint main(void) {\n    return counter_total;\n}\n"
        client.change(file, text: fixed)
        client.definition(file, line: 2, character: 12) { result in
            locations.withLock { $0 = result }
            gotDefinition.signal()
        }
        #expect(gotDefinition.wait(timeout: .now() + 30) == .success)
        #expect(locations.withLock { $0 }.first?.line == 0)
        client.stop()
    }
}
