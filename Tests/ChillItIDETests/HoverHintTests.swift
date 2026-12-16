import AlloyApp
import AlloyUI
@testable import ChillItIDE
import Foundation
import Testing

@MainActor @Suite(.serialized) struct HoverHintTests {
    private func buttons(in widget: Widget) -> [IconButton] {
        ((widget as? IconButton).map { [$0] } ?? []) + widget.children.flatMap(buttons)
    }

    @Test func shortcutsFollowThePlatform() {
        let terminal = HoverHint.of("Terminal (Alt+F12)"), plain = HoverHint.of("Change (all files)"), none = HoverHint.of("")
        #if os(macOS)
        #expect(terminal == "Terminal (⌥F12)")
        #else
        #expect(terminal == "Terminal (Alt+F12)")
        #endif
        #expect(plain == "Change (all files)")
        #expect(none == nil)
    }

    @Test(.timeLimit(.minutes(5))) func buttonsExplainThemselves() throws {
        guard let harness = try WindowHarness(size: CGSize(width: 1500, height: 900)) else { return }
        let window = harness.window, input = harness.context.inputHandler, tip = window.root.hoverTooltip
        defer { window.shutdown() }
        window.showRightTool(.ai)
        for _ in 0..<40 { harness.step() }
        let found = buttons(in: window.rightPanel).filter { !$0.frame.isEmpty }
        let first = try #require(found.first { $0.accessibilityLabel == "New AI Chat" })
        let second = try #require(found.first { $0.accessibilityLabel == "Chat history" })
        func centre(_ widget: Widget) -> CGPoint { CGPoint(x: widget.absoluteFrame.midX, y: widget.absoluteFrame.midY) }

        input.handleHover(at: centre(first))
        harness.step()
        let early = tip.text
        #expect(early == nil)
        let shown = harness.run(until: { tip.text == "New AI Chat" && tip.opacity == 1 }, limit: 3)
        #expect(shown)
        harness.shot("hint")
        let sleeps = harness.sleeps()
        #expect(sleeps, "\(harness.wakeReport)")

        // The next button explains itself at once.
        input.handleHover(at: centre(second))
        let next = tip.text
        #expect(next == "Chat history")

        // A click takes the hint away, and it stays away while the pointer does not leave.
        input.handlePointerDown(PointerEvent(position: centre(second)), viewportSize: CGSize(width: 1500, height: 900))
        input.handlePointerUp(PointerEvent(position: centre(second)))
        window.dismissDropdown()
        input.handleHover(at: centre(second))
        let back = harness.run(until: { tip.text != nil }, limit: 1)
        #expect(!back)
        input.clearHover()

        // Beside the button in the side bar.
        func stripes(in widget: Widget) -> [ToolStripeButton] {
            ((widget as? ToolStripeButton).map { [$0] } ?? []) + widget.children.flatMap(stripes)
        }
        let terminal = try #require(stripes(in: window.root).first { $0.accessibilityLabel == "Terminal (Alt+F12)" })
        input.handleHover(at: centre(terminal))
        let beside = harness.run(until: { tip.opacity == 1 }, limit: 3)
        #expect(beside)
        let right = tip.frame.minX >= terminal.absoluteFrame.maxX
        #expect(right)
        harness.shot("hint-stripe")
    }

    @Test(.timeLimit(.minutes(5))) func anotherLanguageOffersARestart() throws {
        guard let harness = try WindowHarness(size: CGSize(width: 1100, height: 740)) else { return }
        let window = harness.window
        defer { window.shutdown() }
        func button(in widget: AlloyUI.Widget) -> PrimaryButton? {
            if let found = widget as? PrimaryButton, found.accessibilityLabel == "Restart ChillIt" { return found }
            return widget.children.lazy.compactMap { button(in: $0) }.first
        }
        window.settings.language = .english
        window.presentSettings()
        window.settingsOverlay?.showImmediately()
        harness.step()
        #expect(button(in: window.root) == nil)
        window.dismissSettings()
        _ = harness.run(until: { window.settingsOverlay == nil }, limit: 3)

        window.settings.language = .russian
        window.presentSettings()
        window.settingsOverlay?.showImmediately()
        harness.step()
        harness.shot("restart")
        var quits = 0
        harness.context.onRequestQuit = { quits += 1 }
        try #require(button(in: window.root)).onPress()
        #expect(quits == 1 && window.restartsAfterQuit)
    }
}
