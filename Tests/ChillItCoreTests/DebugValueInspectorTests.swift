import ChillItCore
import Foundation
import Synchronization
import Testing

@Suite("DebugValueInspectorTests")
struct DebugValueInspectorTests {
    @Test func formatsValuesAndTypesForRows() {
        #expect(DebugValueInspector.shortTypeName("SapSigur.ZsigurPernr") == "ZsigurPernr")
        #expect(DebugValueInspector.shortTypeName("System.Collections.Generic.List<SapSigur.Item>") == "List<Item>")
        #expect(DebugValueInspector.shortTypeName("System.Collections.Generic.Dictionary<string, App.Models.User[]>")
            == "Dictionary<string, User[]>")
        #expect(DebugValueInspector.shortTypeName("int") == "int")
        #expect(DebugValueInspector.displayValue("{SapSigur.ZsigurPernr}") == "{ZsigurPernr}")
        #expect(DebugValueInspector.displayValue("{Count = 3}") == "{Count = 3}")
        #expect(DebugValueInspector.displayValue("\"a\nb\"") == "\"a⏎b\"")
        #expect(DebugValueInspector.displayValue(String(repeating: "x", count: 300)).count == 241)
        #expect(DebugValueInspector.valueKind("\"70114103\"") == .string)
        #expect(DebugValueInspector.valueKind("42") == .number)
        #expect(DebugValueInspector.valueKind("-1.5") == .number)
        #expect(DebugValueInspector.valueKind("null") == .keyword)
        #expect(DebugValueInspector.valueKind("{ZsigurPernr}") == .object)
        #expect(DebugValueInspector.valueKind("Monday") == .other)
    }

    @Test func extractsIdentifiersChainsAndIndexedExpressions() {
        let line = "    var name = res.Items[3].Name + count;"
        // Hover on `res`
        #expect(DebugValueInspector.expression(in: line, at: 16, language: .csharp) == "res")
        // Hover on `Items`
        #expect(DebugValueInspector.expression(in: line, at: 21, language: .csharp) == "res.Items")
        // Hover on `Name` -> full chain `res.Items[3].Name`
        #expect(DebugValueInspector.expression(in: line, at: 29, language: .csharp) == "res.Items[3].Name")
        // Hover on `count`
        #expect(DebugValueInspector.expression(in: line, at: 36, language: .csharp) == "count")
        // Hover on keyword `var` -> nil
        #expect(DebugValueInspector.expression(in: line, at: 5, language: .csharp) == nil)

        // C++ arrow member access
        let cpp = "return node->children[0]->value;"
        #expect(DebugValueInspector.expression(in: cpp, at: 27, language: .cpp) == "node->children[0]->value")
        #expect(DebugValueInspector.expression(in: cpp, at: 2, language: .cpp) == nil)

        // Members of call results and indices with calls are not evaluated on hover.
        let call = "var n = GetUser().Name + items[GetIndex()].Id;"
        #expect(DebugValueInspector.expression(in: call, at: 19, language: .csharp) == nil)
        #expect(DebugValueInspector.expression(in: call, at: 43, language: .csharp) == nil)
        #expect(DebugValueInspector.expression(in: call, at: 26, language: .csharp) == "items")
    }

    @Test func ignoresCommentsAndStringLiterals() {
        let line = "let s = \"res.Name\" // res.Other"
        #expect(DebugValueInspector.expression(in: line, at: 11, language: .swift) == nil)
        #expect(DebugValueInspector.expression(in: line, at: 24, language: .swift) == nil)
    }

    @Test func buildsChildExpressionPaths() {
        let field = DebugVariable(name: "Name", value: "\"Alice\"", type: "string")
        let elem = DebugVariable(name: "[3]", value: "{Item}", type: "Item")
        let explicit = DebugVariable(name: "Count", value: "5", evaluateName: "customExpr.Count")

        #expect(DebugValueInspector.childExpression(parent: "res", child: field) == "res.Name")
        #expect(DebugValueInspector.childExpression(parent: "res.Items", child: elem) == "res.Items[3]")
        #expect(DebugValueInspector.childExpression(parent: "res", child: explicit) == "customExpr.Count")
    }

    @Test func detectsAndFormatsJSONStrings() {
        let csharpQuoted = "\"{\\\"id\\\":1,\\\"ok\\\":true}\""
        let pretty = DebugValueInspector.prettyJSON(csharpQuoted)
        #expect(pretty != nil)
        #expect(pretty?.contains("\"id\" : 1") == true)
        #expect(pretty?.contains("\"ok\" : true") == true)

        #expect(DebugValueInspector.prettyJSON("\"plain text\"") == nil)
        #expect(DebugValueInspector.availableModes(value: csharpQuoted, type: "string", hasChildren: false).contains(.json))
    }

    @Test func parsesAndFormatsIntegersInMultipleBases() {
        #expect(DebugValueInspector.parseInteger("42") == 42)
        #expect(DebugValueInspector.parseInteger("0x2A") == 42)
        #expect(DebugValueInspector.parseInteger("-16") == -16)
        #expect(DebugValueInspector.parseInteger("not_a_num") == nil)

        let formatted = DebugValueInspector.formatIntegerBases(42)
        #expect(formatted.contains("Dec: 42"))
        #expect(formatted.contains("Hex: 0x2A"))
        #expect(formatted.contains("Bin: 0b0010_1010"))
    }

    private static var hasNetcoredbg: Bool {
        ProcessRunner.locate("dotnet") != nil && (Toolchain.netcoredbg != nil || ProcessRunner.locate("netcoredbg") != nil)
    }

    /// Live C# netcoredbg integration test: hover evaluate, 3-level nested object expansion,
    /// paged collection loading, and surviving a stepOver with updated value.
    @Test(.enabled(if: DebugValueInspectorTests.hasNetcoredbg))
    func inspectsNestedCSharpObjectAndPagedCollectionAcrossStep() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-csdbg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let csproj = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <OutputType>Exe</OutputType>
            <TargetFramework>net8.0</TargetFramework>
          </PropertyGroup>
        </Project>
        """
        let program = """
        using System.Collections.Generic;
        class Employee { public string Name = "Alice"; }
        class Dept { public Employee Lead = new Employee(); }
        class Company { public Dept Head = new Dept(); public int[] Numbers = new int[120]; }
        class Program {
            static void Main() {
                var c = new Company();
                for (int i = 0; i < 120; i++) c.Numbers[i] = i;
                int step = 1;
                step = 2;
                System.Console.WriteLine(step + c.Head.Lead.Name);
            }
        }
        """
        try csproj.write(to: dir.appendingPathComponent("App.csproj"), atomically: false, encoding: .utf8)
        let programURL = dir.appendingPathComponent("Program.cs")
        try program.write(to: programURL, atomically: false, encoding: .utf8)

        let build = try ProcessRunner.run("dotnet", ["build", "-c", "Debug"], in: dir)
        try #require(build.succeeded)
        let dll = dir.appendingPathComponent("bin/Debug/net8.0/App.dll")
        try #require(FileManager.default.fileExists(atPath: dll.path))

        let session = DebugSession(launch: DebugLaunch(adapter: .netcoredbg, program: dll, directory: dir))
        let stopped = DispatchSemaphore(value: 0)
        let threadBox = Mutex<Int?>(nil)
        session.onEvent = { ev in
            if case .stopped(let t, _, _) = ev {
                threadBox.withLock { $0 = t }
                stopped.signal()
            }
        }
        session.setBreakpoints(programURL, [SourceBreakpoint(line: 8)], send: false)
        try session.start()
        defer { session.stop() }
        #expect(stopped.wait(timeout: .now() + 45) == .success)
        let thread = try #require(threadBox.withLock { $0 })

        func topFrame() throws -> DebugStackFrame {
            let sem = DispatchSemaphore(value: 0)
            let box = Mutex<[DebugStackFrame]>([])
            session.stackTrace(thread: thread) { result in box.withLock { $0 = result }; sem.signal() }
            #expect(sem.wait(timeout: .now() + 15) == .success)
            return try #require(box.withLock { $0.first })
        }

        let frame1 = try topFrame()
        let evalSem = DispatchSemaphore(value: 0)
        let evalBox = Mutex<DebugEvaluation?>(nil)
        session.evaluateDetailed("c", frame: frame1.id, context: "hover") { res in
            if case .success(let e) = res { evalBox.withLock { $0 = e } }
            evalSem.signal()
        }
        #expect(evalSem.wait(timeout: .now() + 15) == .success)
        let companyEval = try #require(evalBox.withLock { $0 })
        #expect(companyEval.reference > 0)

        func children(_ ref: Int, filter: String? = nil, start: Int? = nil, count: Int? = nil) -> [DebugVariable] {
            let sem = DispatchSemaphore(value: 0)
            let box = Mutex<[DebugVariable]>([])
            session.children(of: ref, filter: filter, start: start, count: count) { items in box.withLock { $0 = items }; sem.signal() }
            _ = sem.wait(timeout: .now() + 15)
            return box.withLock { $0 }
        }

        // Level 1 -> Level 2 -> Level 3 expansion
        let level1 = children(companyEval.reference)
        let head = try #require(level1.first { $0.name == "Head" })
        let level2 = children(head.reference)
        let lead = try #require(level2.first { $0.name == "Lead" })
        let level3 = children(lead.reference)
        let nameVar = try #require(level3.first { $0.name == "Name" })
        #expect(nameVar.value.contains("Alice"))

        // Paged collection fetch (50 + 50 elements from 120-element array)
        let numbers = try #require(level1.first { $0.name == "Numbers" })
        let page1 = children(numbers.reference, filter: numbers.indexedVariables != nil ? "indexed" : nil, start: 0, count: 50)
        #expect(page1.count == 50)
        let page2 = children(numbers.reference, filter: numbers.indexedVariables != nil ? "indexed" : nil, start: 50, count: 50)
        #expect(page2.count == 50)

        // Step over and verify re-evaluation succeeds on next stop
        session.stepOver(thread: thread)
        #expect(stopped.wait(timeout: .now() + 20) == .success)
        let frame2 = try topFrame()
        let stepSem = DispatchSemaphore(value: 0)
        let stepBox = Mutex<DebugEvaluation?>(nil)
        session.evaluateDetailed("step", frame: frame2.id, context: "watch") { res in
            if case .success(let e) = res { stepBox.withLock { $0 = e } }
            stepSem.signal()
        }
        #expect(stepSem.wait(timeout: .now() + 15) == .success)
        #expect(stepBox.withLock { $0?.result } == "1")
    }
}
