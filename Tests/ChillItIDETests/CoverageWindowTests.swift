#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

@MainActor @Suite(.serialized, .enabled(if: ProcessRunner.locate("swift") != nil))
struct CoverageWindowTests {
    @Test(.timeLimit(.minutes(5))) func colorsTheLines() throws {
        guard let project = try WindowProject({ folder in
            let files = [
                "Package.swift": "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Shop\", targets: [.target(name: \"Shop\"), .testTarget(name: \"ShopTests\", dependencies: [\"Shop\"])])\n",
                "Sources/Shop/Sign.swift": "public func sign(_ n: Int) -> String {\n    if n < 0 {\n        return \"-\"\n    }\n    return \"+\"\n}\n",
                "Sources/Shop/Price.swift": "public func price(_ n: Int) -> Int {\n    n * 2\n}\n",
                "Tests/ShopTests/SignTests.swift": "import Testing\nimport Shop\n@Test func plus() { #expect(sign(1) == \"+\") }\n",
            ]
            for (name, text) in files {
                let url = folder.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileIOGate.write(Data(text.utf8), to: url)
            }
        }) else { return }
        defer { project.close() }
        let window = project.window, pane = window.testsPane
        let editor = try project.show("Sources/Shop/Sign.swift")
        window.showBottomTool(.tests)
        let hasTarget = project.run(until: { pane.activeTarget != nil }, limit: 20)
        #expect(hasTarget)
        try project.click("With Coverage", in: pane)
        let isMeasured = project.run(until: { pane.coverage != nil }, limit: 200)
        #expect(isMeasured)
        project.steps()
        let colors = editor.lineNumberColors
        #expect(colors.count >= 5 && colors[2] != colors[4])
        project.harness.shot("coverage")
        try project.type("// ")
        let left = editor.lineNumberColors.count
        #expect(left == 0)
        try project.click("Hide Coverage", in: pane)
        let isHidden = pane.coverage == nil
        #expect(isHidden)
    }
}
#endif
