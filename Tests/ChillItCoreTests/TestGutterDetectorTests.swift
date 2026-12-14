import Foundation
import Testing
@testable import ChillItCore

@Suite("TestGutterDetectorTests")
struct TestGutterDetectorTests {
    @Test func detectsSwiftTestingAndXCTest() {
        let lines = [
            "@Suite(\"Math\")",
            "struct MathTests {",
            "    @Test func addsNumbers() {",
            "        #expect(1 + 1 == 2)",
            "    }",
            "}",
            "final class LegacyTests: XCTestCase {",
            "    func testSubtraction() {}",
            "    func helper() {}",
            "}"
        ]
        let found = TestGutterDetector.detect(lines: lines, language: .swift)
        #expect(found.count == 4)
        #expect(found[0] == DetectedTestSymbol(line: 1, name: "MathTests", suite: nil, isSuite: true, filter: "MathTests"))
        #expect(found[1] == DetectedTestSymbol(line: 2, name: "addsNumbers", suite: "MathTests", isSuite: false, filter: "MathTests.addsNumbers"))
        #expect(found[2] == DetectedTestSymbol(line: 6, name: "LegacyTests", suite: nil, isSuite: true, filter: "LegacyTests"))
        #expect(found[3] == DetectedTestSymbol(line: 7, name: "testSubtraction", suite: "LegacyTests", isSuite: false, filter: "LegacyTests.testSubtraction"))
    }

    @Test func detectsCSharpXUnitAndMSTest() {
        let lines = [
            "[TestClass]",
            "public class CalculatorTests {",
            "    [Fact]",
            "    public void AddsTwoNumbers() {}",
            "    [Theory]",
            "    [InlineData(1, 2)]",
            "    public void Multiplies(int a, int b) {}",
            "}"
        ]
        let found = TestGutterDetector.detect(lines: lines, language: .csharp)
        #expect(found.count == 3)
        #expect(found[0].isSuite && found[0].name == "CalculatorTests")
        #expect(found[1].filter == "CalculatorTests.AddsTwoNumbers")
        #expect(found[2].filter == "CalculatorTests.Multiplies")
    }

    @Test func detectsPythonAndCppAndJSTests() {
        let py = [
            "class TestParser:",
            "    def test_empty(self):",
            "        pass",
            "def test_standalone():",
            "    pass"
        ]
        let pyFound = TestGutterDetector.detect(lines: py, language: .python)
        #expect(pyFound.map(\.name) == ["TestParser", "test_empty", "test_standalone"])

        let cpp = ["TEST(VectorTest, PushBack) {", "}", "TEST_F(Fixture, Empty) {}"]
        let cppFound = TestGutterDetector.detect(lines: cpp, language: .cpp)
        #expect(cppFound.map(\.filter) == ["VectorTest.PushBack", "Fixture.Empty"])

        let js = ["describe('auth', () => {", "  it('logs in', () => {})", "})"]
        let jsFound = TestGutterDetector.detect(lines: js, language: .typescript)
        #expect(jsFound.map(\.name) == ["auth", "logs in"])
    }

    @Test func matchesStatusAndExtractsFailureLine() {
        let sym = DetectedTestSymbol(line: 2, name: "addsNumbers", suite: "MathTests", isSuite: false, filter: "MathTests.addsNumbers")
        let result = TestCaseResult(
            suite: "AppTests.MathTests",
            name: "addsNumbers()",
            selector: "AppTests.MathTests/addsNumbers()",
            status: .failed,
            output: "Expectation failed at MathTests.swift:14: 1 == 2"
        )
        #expect(TestGutterDetector.status(for: sym, in: [result]) == .failed)
        #expect(TestGutterDetector.extractFailureLine(from: result.output, fileName: "MathTests.swift") == 13)
    }

    @Test func testGutterSettingDefaultsOnAndRoundTrips() throws {
        var settings = EditorSettings()
        #expect(settings.showTestGutterIcons == true)
        settings.showTestGutterIcons = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(EditorSettings.self, from: data)
        #expect(decoded.showTestGutterIcons == false)
    }
}
