@testable import ChillItCore
import Foundation
import Testing

struct TestRunnerTests {
    @Test
    func detectsTestTargetsFromWorkspaceFiles() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["Package.swift", "pyproject.toml", "App.slnx", "settings.gradle.kts", "CMakeLists.txt"] {
            let text = path == "pyproject.toml" ? "[tool.pytest.ini_options]\n" : ""
            try write(text, path, in: root)
        }
        let targets = TestRunner.detect(in: WorkspaceFileIndex.build(root: root))
        #expect(targets.map(\.kind) == [.swift, .pytest, .dotnet, .gradle, .ctest])
        #expect(targets.first { $0.kind == .dotnet }?.project == "App.slnx")
    }

    @Test
    func parsesJUnitForSwiftPytestAndGradle() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("""
        <testsuites><testsuite>
          <testcase classname="Example.Suite" name="works()" time="0.012" />
          <testcase classname="Example.Suite" name="broken()" time="0.1"><failure message="Suite.swift:42: failed"/></testcase>
          <testcase classname="Example.Suite" name="later()"><skipped message="Not supported"/></testcase>
        </testsuite></testsuites>
        """, "swift.xml", in: root)
        let swift = try TestReportParser.junit(root.appendingPathComponent("swift.xml"), kind: .swift)
        #expect(swift.map(\.status) == [.passed, .failed, .skipped])
        #expect(swift[0].duration == 0.012)
        #expect(swift[1].location == TestSourceLocation(path: "Suite.swift", line: 42))
        #expect(swift[1].selector == "Example.Suite/broken()")

        try write("""
        [{"id":"tests/test_math.py::TestMath::test_equal[one::two]","path":"tests/test_math.py","line":42}]
        """, "collected.json", in: root)
        try write("""
        <testsuites><testsuite>
          <testcase classname="tests.test_math.TestMath" name="test_equal[one::two]" time="0.01">
            <properties><property name="chillit.nodeid" value="tests/test_math.py::TestMath::test_equal[one::two]"/></properties>
            <failure message="mismatch">assert 1 == 2</failure>
          </testcase>
        </testsuite></testsuites>
        """, "pytest.xml", in: root)
        let discovery = try TestReportParser.pytestCollection(root.appendingPathComponent("collected.json"))
        let pytest = try TestReportParser.junit(root.appendingPathComponent("pytest.xml"), kind: .pytest, collection: discovery)
        #expect(pytest.first?.suite == "tests/test_math.py::TestMath")
        #expect(pytest.first?.name == "test_equal[one::two]")
        #expect(pytest.first?.selector == "tests/test_math.py::TestMath::test_equal[one::two]")
        #expect(pytest.first?.location == TestSourceLocation(path: "tests/test_math.py", line: 42))

        try write("""
        <testsuite><testcase classname="example.ExampleTest" name="testMath(int)[1]" time="0.05">
          <failure message="Asserting"><![CDATA[
          at org.junit.Assert.assertEquals(Assert.java:89)
          at example.ExampleTest.testMath(ExampleTest.java:11)
          ]]></failure>
        </testcase></testsuite>
        """, "gradle.xml", in: root)
        let jvm = try TestReportParser.junit(root.appendingPathComponent("gradle.xml"), kind: .gradle, scope: ":lib:test")
        #expect(jvm.first?.id.scope == ":lib:test")
        #expect(jvm.first?.selector == "example.ExampleTest.testMath")
        #expect(jvm.first?.location == TestSourceLocation(path: "ExampleTest.java", line: 11))
    }

    @Test
    func parsesTRXDefinitionsAndWindowsStackTraces() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(#"""
        <TestRun xmlns="http://microsoft.com/schemas/VisualStudio/TeamTest/2010">
          <TestDefinitions><UnitTest id="one" storage="example.dll">
            <TestMethod className="Example.Tests.MathTests" name="Adds" />
          </UnitTest></TestDefinitions>
          <Results><UnitTestResult testId="one" testName="Adds(x: 2)" outcome="Failed" duration="00:01:02.250">
            <Output><ErrorInfo><Message>Expected &lt;3&gt;</Message><StackTrace>
              at Example.Tests.MathTests.Adds() in C:\My Projects\MathTests.cs:line 27
            </StackTrace></ErrorInfo></Output>
          </UnitTestResult></Results>
        </TestRun>
        """#, "report.trx", in: root)
        let tests = try TestReportParser.trx(root.appendingPathComponent("report.trx"))
        let test = try #require(tests.first)
        #expect(test.status == .failed)
        #expect(test.selector == "Example.Tests.MathTests.Adds")
        #expect(test.duration == 62.25)
        #expect(test.output.contains("Expected <3>"))
        #expect(test.location == TestSourceLocation(path: #"C:\My Projects\MathTests.cs"#, line: 27))
    }

    @Test
    func preservesXCTestSkipsAndFailureSourceFromConsole() {
        let tests = TestReportParser.xctestConsole("""
        Test Case '-[Fixture.ExampleTests testSkipped]' started.
        /fixture/ExampleTests.swift:7: -[Fixture.ExampleTests testSkipped] : Test skipped - Not supported
        Test Case '-[Fixture.ExampleTests testSkipped]' skipped (0.001 seconds).
        Test Case 'Fixture.ExampleTests.testFailed' started.
        /fixture/ExampleTests.swift:21: error: Fixture.ExampleTests.testFailed : Expected a match
        Test Case 'Fixture.ExampleTests.testFailed' failed (0.12 seconds).
        """)
        #expect(tests.map(\.status) == [.skipped, .failed])
        #expect(tests.last?.selector == "Fixture.ExampleTests/testFailed")
        #expect(tests.last?.location == TestSourceLocation(path: "/fixture/ExampleTests.swift", line: 21))
    }

    @Test(.enabled(if: ProcessRunner.locate("cmake") != nil && ProcessRunner.locate("ctest") != nil))
    func ctestDiscoversReportsAndRerunsOnlyFailures() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("""
        cmake_minimum_required(VERSION 3.21)
        project(ChillItCTest NONE)
        enable_testing()
        add_test(NAME smoke+pass COMMAND ${CMAKE_COMMAND} -E true)
        add_test(NAME smoke+fail COMMAND ${CMAKE_COMMAND} -E echo "CMakeLists.txt:5: expected failure")
        set_tests_properties(smoke+fail PROPERTIES FAIL_REGULAR_EXPRESSION "expected failure")
        add_test(NAME skip COMMAND ${CMAKE_COMMAND} -E false)
        set_tests_properties(skip PROPERTIES SKIP_RETURN_CODE 1)
        """, "CMakeLists.txt", in: root)
        let target = try #require(TestRunner.detect(in: WorkspaceFileIndex.build(root: root)).first)
        let discovery = try TestRunner.perform(.discover, on: target)
        #expect(discovery.error == nil)
        #expect(discovery.tests.count == 3)
        #expect(discovery.tests.allSatisfy { $0.status == .notRun && $0.location != nil })
        let all = try TestRunner.perform(.runAll, on: target)
        #expect(all.error == nil)
        #expect(Set(all.tests.map(\.status)) == [.passed, .failed, .skipped])
        #expect(all.tests.first { $0.status == .failed }?.location?.line == 5)
        let rerun = try TestRunner.perform(.rerun(all.tests), on: target)
        #expect(rerun.error == nil)
        #expect(rerun.tests.map(\.name) == ["smoke+fail"])
        #expect(rerun.mergingRerun(into: all.tests).count == 3)
    }

    /// Every kind of run gives pytest its arguments in the right places; one without coverage once lost them on Windows.
    @Test(.enabled(if: (try? ProcessRunner.run(Toolchain.python(), ["-c", "import pytest"]))?.succeeded == true))
    func runsPytest() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("[pytest]\n", "pytest.ini", in: root)
        try write("def test_adds():\n    assert 1 + 1 == 2\n\n\ndef test_fails():\n    assert 1 == 2\n", "test_sums.py", in: root)
        let target = try #require(TestRunner.detect(in: WorkspaceFileIndex.build(root: root)).first)
        #expect(try TestRunner.perform(.discover, on: target).tests.map(\.name) == ["test_adds", "test_fails"])
        let all = try TestRunner.perform(.runAll, on: target)
        #expect(all.error == nil, "\(all.error ?? "")")
        #expect(all.tests.map(\.status) == [.passed, .failed])
        #expect(try TestRunner.perform(.rerun(all.tests), on: target).tests.map(\.name) == ["test_fails"])
        #expect(try TestRunner.perform(.runFilter("adds"), on: target).tests.map(\.name) == ["test_adds"])
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("test-runner-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ text: String, _ path: String, in root: URL) throws {
        try FileIOGate.write(Data(text.utf8), to: root.appendingPathComponent(path))
    }
}
