@testable import ChillItCore
import Foundation
import Synchronization
import Testing

/// Starts each bundled language server and waits for an answer. Runs only when
/// CHILLIT_TOOLS points at a bundle made by Scripts/fetch-tools.swift.
struct BundledToolsProbe {
    static let enabled = ProcessInfo.processInfo.environment["CHILLIT_TOOLS"] != nil

    @Test(.enabled(if: enabled))
    func csharpProjectReference() throws {
        guard ProcessRunner.locate("dotnet") != nil else { return }
        let command = try #require(Toolchain.csharpCommand())
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(".build/Probe \(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileIOGate.write(Data(text.utf8), to: url)
        }
        try write("Test.slnx", #"<Solution><Project Path="App/App.csproj"/><Project Path="Lib/Lib.csproj"/></Solution>"#)
        for name in ["App", "Lib"] {
            let reference = name == "App" ? #"<ItemGroup><ProjectReference Include="../Lib/Lib.csproj"/></ItemGroup>"# : ""
            try write("\(name)/\(name).csproj", """
                <Project Sdk="Microsoft.NET.Sdk">
                  <PropertyGroup><TargetFramework>net10.0</TargetFramework></PropertyGroup>
                  \(reference)
                </Project>
                """)
        }
        let text = "using Data; public class Use(Context db) { public void Run() {} public void Start() { Run(); Run(); } }"
        try write("App/Use.cs", text)
        try write("Lib/Context.cs", "namespace Data; public class Context {}")
        _ = try ProcessRunner.run("dotnet", ["restore", "Test.slnx"], in: root)
        let file = root.appendingPathComponent("App/Use.cs")
        let context = CSharpWorkspace.resolve(file: file, workspace: root)
        let solution = try #require(context.solution)
        let client = LanguageServerClient(name: "C#", command: command + ["--solution", solution], root: context.root)
        let ready = DispatchSemaphore(value: 0)
        client.onSemanticRefresh = { ready.signal() }
        try client.start()
        defer { client.stop() }
        client.open(file, languageID: "csharp", text: text)
        try #require(ready.wait(timeout: .now() + 60) == .success)
        let finished = DispatchGroup()
        let found = Mutex(false)
        let tokens = Mutex<[SyntaxToken]>([])
        finished.enter()
        client.definition(file, line: 0, character: 31) { locations in
            found.withLock { $0 = locations.contains { $0.url.lastPathComponent == "Context.cs" } }
            finished.leave()
        }
        finished.enter()
        client.semanticTokens(file, text: text) { map in
            tokens.withLock { $0 = map?.tokens(for: text, language: .csharp) ?? [] }
            finished.leave()
        }
        try #require(finished.wait(timeout: .now() + 60) == .success)
        #expect(found.withLock { $0 })
        #expect(tokens.withLock { $0.contains(SyntaxToken("db", .parameter)) })
        #expect(tokens.withLock { $0.contains(SyntaxToken("Context", .type)) })
        try #require(client.supportsUsageCounts)
        let counted = DispatchSemaphore(value: 0)
        let count = Mutex<Int?>(nil)
        client.documentSymbols(file) { symbols in
            guard let method = symbols.first(where: { $0.showsUsageCount && $0.name.hasPrefix("Run") }) else {
                counted.signal()
                return
            }
            client.usages(file, symbol: method) { locations in
                count.withLock { $0 = locations?.count }
                counted.signal()
            }
        }
        try #require(counted.wait(timeout: .now() + 60) == .success)
        #expect(count.withLock { $0 } == 2)
    }

    @Test(.enabled(if: enabled), arguments: [
        ("main.ts", "const answer: number = 42;"),
        ("index.html", "<main>Hello</main>"),
        ("style.css", "main { color: red; }"),
        ("main.py", "print('hi')\n"),
        ("main.cpp", "int main() { return 0; }\n"),
        ("Main.java", "class Main { public static void main(String[] a) {} }\n"),
        ("Main.kt", "fun main() { println(1) }\n"),
        ("Program.cs", "System.Console.WriteLine(1);\n")
    ])
    func answers(file: String, text: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(file)
        try FileIOGate.write(Data(text.utf8), to: url)

        // csharp-ls runs on the user's .NET SDK, which is not bundled.
        if file.hasSuffix(".cs") && ProcessRunner.locate("dotnet") == nil { return }
        let language = SourceLanguage(fileName: file)
        let entry = try #require(LanguageServerCatalog.entry(for: language, fileName: file))
        let command = try #require(LanguageServerCatalog.availableCommand(for: entry))
        #expect(command.first?.contains("ChillIt") == true || command.contains { $0.contains("/Tools/") },
                "\(entry.name) did not use the bundle: \(command)")

        let client = LanguageServerClient(name: entry.name, command: command, root: root)
        defer { client.stop() }
        let exit = Mutex<String?>(nil)
        let answered = DispatchSemaphore(value: 0)
        client.onExit = { message in
            exit.withLock { $0 = message }
            answered.signal()
        }
        try client.start()
        client.open(url, languageID: entry.languageID, text: text)
        client.hover(url, line: 0, character: 1) { _ in answered.signal() }
        #expect(answered.wait(timeout: .now() + 120) == .success, "\(entry.name) did not answer")
        #expect(exit.withLock { $0 } == nil, "\(entry.name): \(exit.withLock { $0 } ?? "")")
    }
}
