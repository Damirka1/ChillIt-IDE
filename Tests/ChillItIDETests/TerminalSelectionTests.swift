import AlloyApp
import AlloyUI
import ChillItCore
@testable import ChillItIDE
import Foundation
import Testing

@MainActor @Suite(.serialized) struct TerminalSelectionTests {
    @Test(.timeLimit(.minutes(5))) func selectsTextAndOpensLinksInTheRunConsole() throws {
        let size = CGSize(width: 1500, height: 900)
        guard let harness = try WindowHarness(size: size) else { return }
        let window = harness.window, input = harness.context.inputHandler
        defer { window.shutdown() }
        window.showBottomTool(.run)
        let terminal = window.runPane.terminal
        terminal.appendOutput("hello world\nsee https://example.com/docs now\n")
        for _ in 0..<20 { harness.step() }
        var opened: [URL] = []
        terminal.onOpenURL = { opened.append($0) }

        func press(_ point: CGPoint, clicks: Int = 1, modifiers: KeyModifiers = []) {
            input.handlePointerDown(PointerEvent(position: point, modifiers: modifiers, clickCount: clicks), viewportSize: size)
        }
        func release(_ point: CGPoint) { input.handlePointerUp(PointerEvent(position: point)) }

        // A drag selects instead of scrolling the output.
        let start = terminal.windowPoint(line: 0, column: 0), end = terminal.windowPoint(line: 0, column: 4)
        press(CGPoint(x: start.x - 3, y: start.y))
        input.handlePointerMoved(PointerEvent(position: CGPoint(x: end.x + 3, y: end.y)))
        release(end)
        harness.step()
        #expect(terminal.selectedText == "hello")
        #expect(input.focusedWidget === terminal)

        // A double click selects a word, a triple click the line.
        let world = terminal.windowPoint(line: 0, column: 8)
        press(world); release(world)
        press(world, clicks: 2); release(world)
        #expect(terminal.selectedText == "world")
        press(world, clicks: 3); release(world)
        #expect(terminal.selectedText == "hello world")

        // Ctrl+C copies the selection (and does not interrupt), also on a Russian layout.
        let copied = input.handleKey(KeyEvent(key: .character("с"), physical: .character("c"), modifiers: .control))
        #expect(copied)
        #expect(terminal.selectedText.isEmpty)

        // Hovering a URL underlines it, and a click in the Run console opens it.
        let link = terminal.windowPoint(line: 1, column: 10)
        input.handleHover(at: link)
        harness.step()
        #expect(terminal.hoveredLinkTarget == .url("https://example.com/docs"))
        press(link); release(link)
        #expect(opened == [URL(string: "https://example.com/docs")!])
        #expect(terminal.selectedText.isEmpty)

        // Shift+click extends; dragging from a link selects rather than opens.
        // Left of the cells' middle: exactly there the nearest boundary depends on rounding.
        func before(_ column: Int) -> CGPoint {
            let middle = terminal.windowPoint(line: 1, column: column)
            return CGPoint(x: middle.x - 2, y: middle.y)
        }
        press(before(0)); release(before(0))
        press(before(3), modifiers: .shift); release(before(3))
        #expect(terminal.selectedText == "see")
        press(link)
        input.handlePointerMoved(PointerEvent(position: terminal.windowPoint(line: 1, column: 14)))
        release(terminal.windowPoint(line: 1, column: 14))
        #expect(opened.count == 1)
        #expect(!terminal.selectedText.isEmpty)
        harness.shot("terminal-selection")
    }
}
