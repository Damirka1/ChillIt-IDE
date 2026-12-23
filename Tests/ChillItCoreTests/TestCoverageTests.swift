@testable import ChillItCore
import Foundation
import Testing

struct TestCoverageTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("coverage-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, _ name: String, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileIOGate.write(Data(text.utf8), to: url)
        return url
    }

    @Test func regionsBecomeLines() {
        // A function on lines 1–5 that ran twice; its `if` body on lines 2–4 never did.
        let json = #"{"data":[{"files":[{"filename":"/p/a.swift","segments":[[1,10,2,true,true,false],[2,8,0,true,true,false],[4,3,2,true,false,false],[5,2,0,false,false,false]]}]}]}"#
        #expect(TestCoverage.llvm(Data(json.utf8)).files["/p/a.swift"] == [1: 2, 2: 2, 3: 0, 4: 0, 5: 2])
    }

    @Test func readsPythonReports() {
        let root = URL(fileURLWithPath: "/p")
        let json = #"{"files":{"shop/cart.py":{"executed_lines":[1,2],"missing_lines":[4]},"tests/test_cart.py":{"executed_lines":[1],"missing_lines":[]}}}"#
        let own = TestCoverage.python(Data(json.utf8), in: root).own(in: root)
        #expect(Array(own.files.values) == [[1: 1, 2: 1, 4: 0]] && own.files.keys.first?.hasSuffix("/p/shop/cart.py") == true)
        #expect(abs(own.share - 2.0 / 3) < 0.001)
    }

    @Test func readsCoberturaAndJacoco() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let cart = try write("", "Shop/Cart.cs", in: root), kotlin = try write("", "app/src/main/kotlin/a/b/Cart.kt", in: root)
        let cobertura = try write("""
        <coverage><sources><source>\(WorkspacePaths.display(root))/</source></sources><packages><package><classes><class filename="Shop/Cart.cs">
        <methods><method><lines><line number="3" hits="9"/></lines></method></methods>
        <lines><line number="3" hits="1"/><line number="4" hits="0"/></lines></class></classes></package></packages></coverage>
        """, "c.xml", in: root)
        #expect(try TestCoverage.cobertura(cobertura, in: root).files.values.first == [3: 1, 4: 0])
        let jacoco = try write("""
        <report name="app"><package name="a/b"><sourcefile name="Cart.kt"><line nr="7" mi="0" ci="4"/><line nr="8" mi="2" ci="0"/></sourcefile></package></report>
        """, "j.xml", in: root)
        #expect(try TestCoverage.jacoco(jacoco, files: [cart, kotlin]).files == [WorkspacePaths.display(kotlin): [7: 4, 8: 0]])
    }

    #if os(macOS)
    @Test(.enabled(if: ProcessRunner.locate("swift") != nil), .timeLimit(.minutes(5)))
    func measuresASwiftPackage() throws {
        let root = try folder().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try write("// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Shop\", targets: [.target(name: \"Shop\"), .testTarget(name: \"ShopTests\", dependencies: [\"Shop\"])])\n", "Package.swift", in: root)
        let source = try write("public func sign(_ n: Int) -> String {\n    if n < 0 {\n        return \"-\"\n    }\n    return \"+\"\n}\n", "Sources/Shop/Sign.swift", in: root)
        _ = try write("import Testing\nimport Shop\n@Test func plus() { #expect(sign(1) == \"+\") }\n", "Tests/ShopTests/SignTests.swift", in: root)
        let report = try TestRunner.perform(.runAllWithCoverage, on: TestTarget(kind: .swift, directory: root, project: nil))
        #expect(report.tests.map(\.status) == [.passed])
        let files = try #require(report.coverage).files
        #expect(files.count == 1)
        let lines = try #require(files.first { $0.key.hasSuffix("Shop/Sign.swift") }?.value, Comment(rawValue: "\(source.path) in \(files.keys)"))
        #expect(lines[3] == 0 && lines[5] == 1)
    }
    #endif
}
