#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

@MainActor @Suite(.serialized)
struct SplitWindowTests {
    @Test(.timeLimit(.minutes(2))) func twoFilesNextToEachOther() throws {
        guard let project = try WindowProject({ folder in
            for (name, text) in ["one.swift": "struct One {\n    let value = 1\n}\n", "two.swift": "struct Two {\n    let value = 2\n}\n",
                                 "three.swift": "struct Three {}\n"] {
                try FileIOGate.write(Data(text.utf8), to: folder.appendingPathComponent(name))
            }
        }) else { return }
        defer { project.close() }
        let area = project.window.editorArea
        let one = try project.show("one.swift")
        let two = try project.show("two.swift")
        project.press(.character("\\"), .command, characters: "\\")
        project.steps()
        project.harness.shot("split")
        project.expect(area.isSplit && !one.absoluteFrame.isEmpty && one.absoluteFrame.maxX <= two.absoluteFrame.minX)

        // A click moves the commands over, and so does a tab.
        project.click(at: CGPoint(x: one.absoluteFrame.midX, y: one.absoluteFrame.midY))
        project.steps()
        project.expect(area.otherID?.hasSuffix("two.swift") == true && area.id(holding: one)?.hasSuffix("one.swift") == true)
        let three = try project.show("three.swift")
        project.expect(three.absoluteFrame.maxX <= two.absoluteFrame.minX)
        project.press(.character("\\"), [.command, .alt], characters: "\\")
        project.steps()
        project.expect(area.otherID?.hasSuffix("three.swift") == true)
        area.turn()
        project.steps()
        project.harness.shot("split-down")
        project.expect(three.absoluteFrame.maxY <= two.absoluteFrame.minY)

        // Closing the file of a half leaves the other one alone.
        project.press(.character("w"), .command, characters: "w")
        project.steps()
        project.expect(!area.isSplit && project.openTabs.contains("two.swift") == false && project.openTabs.contains("three.swift"))
    }
}
#endif
