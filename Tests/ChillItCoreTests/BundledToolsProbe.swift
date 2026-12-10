@testable import ChillItCore
import Foundation
import Synchronization
import Testing

/// Starts each bundled language server and waits for an answer. Runs only when
/// CHILLIT_TOOLS points at a bundle made by Scripts/fetch-tools.swift.
struct BundledToolsProbe {
    static let enabled = ProcessInfo.processInfo.environment["CHILLIT_TOOLS"] != nil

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
