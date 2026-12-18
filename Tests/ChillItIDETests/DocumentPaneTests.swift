import AlloyApp
import AlloyUI
@testable import ChillItCore
import Foundation
import Testing
@testable import ChillItIDE
#if os(macOS)
import CoreGraphics

/// Hover documentation, the Markdown split and PDF pages in the real window.
@MainActor @Suite(.serialized) struct DocumentPaneTests {
    private static let size = CGSize(width: 1500, height: 900)

    private func all<T: Widget>(_ type: T.Type, in widget: Widget) -> [T] {
        ((widget as? T).map { [$0] } ?? []) + widget.children.flatMap { all(type, in: $0) }
    }

    private func open(_ files: [String: Data], show name: String, body: (WindowHarness, URL) throws -> Void) throws {
        guard let harness = try WindowHarness(size: Self.size) else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ChillItDocs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { harness.window.shutdown(); try? FileManager.default.removeItem(at: folder) }
        for (name, data) in files { try data.write(to: folder.appendingPathComponent(name)) }
        harness.window.open(path: folder.path)
        _ = harness.run(until: { harness.window.openFolder != nil && !harness.window.isOpening && !harness.window.isIndexing })
        harness.window.open(path: folder.appendingPathComponent(name).path)
        _ = harness.run(until: { harness.window.displayedDocumentURL?.lastPathComponent == name })
        for _ in 0..<20 { harness.step() }
        try body(harness, folder)
    }

    @Test(.timeLimit(.minutes(5))) func restingPointerShowsTheComment() throws {
        let main = "import { area } from './shape.js'\n\nconst size = area(2, 3)\nconsole.log(size)\n"
        let shape = "/**\n * Area of a rectangle, in square metres. Both sides\n * must be positive.\n * @param {number} width the longer side\n * @param {number} height the shorter side\n * @returns {number} width times height\n */\nexport function area(width, height) {\n  return width * height\n}\n"
        try open(["main.js": Data(main.utf8), "shape.js": Data(shape.utf8)], show: "main.js") { harness, _ in
            let root = harness.window.root, input = harness.context.inputHandler
            let editor = try #require(all(CodeEditorWidget.self, in: root).first { $0.text == main })
            func point(_ line: Int, _ column: Int) -> CGPoint {
                let caret = editor.caretRect(for: editor.characterIndex(for: CodePosition(line: line, column: column)))
                return CGPoint(x: editor.absoluteFrame.minX + caret.minX + 2, y: editor.absoluteFrame.minY + caret.midY)
            }
            var popup: QuickDocumentationPopup? { all(QuickDocumentationPopup.self, in: root).first }

            input.resignFirstResponder()   // a blinking caret keeps the window awake
            input.handleHover(at: point(2, 14))
            harness.step()
            #expect(popup == nil)
            let shown = harness.run(until: { popup != nil }, limit: 5)
            #expect(shown)
            harness.shot("hover-docs")
            let text = popup?.plainText ?? ""
            #expect(text.contains("export function area(width, height)"))
            #expect(text.contains("Area of a rectangle, in square metres. Both sides must be positive."))
            #expect(text.contains("`width` — the longer side"))

            // The pointer may enter the card; it stays until the pointer leaves.
            let card = try #require(popup?.cardFrame)
            input.handleHover(at: CGPoint(x: card.midX, y: card.midY))
            let closedInside = harness.run(until: { popup == nil }, limit: 0.8)
            #expect(!closedInside)
            let sleeps = harness.sleeps()
            #expect(sleeps, "\(harness.wakeReport)")
            input.handleHover(at: CGPoint(x: editor.absoluteFrame.midX, y: editor.absoluteFrame.maxY - 60))
            let closed = harness.run(until: { popup == nil }, limit: 3)
            #expect(closed)

            // Keywords and strings have nothing to say.
            input.handleHover(at: point(0, 2))
            let keyword = harness.run(until: { popup != nil }, limit: 1)
            #expect(!keyword)
        }
    }

    /// Like F12 into a library: the file is one more tab, the project stays, and Back returns.
    @Test(.timeLimit(.minutes(5))) func fileOutsideTheProjectKeepsTheProject() throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("ChillItLibrary-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: library) }
        let outside = library.appendingPathComponent("Swift.swiftinterface")
        try Data("public struct Int {}\n".utf8).write(to: outside)
        try open(["main.js": Data("let a = 1\n".utf8)], show: "main.js") { harness, _ in
            let window = harness.window, project = window.openFolder
            window.open(path: outside.path)
            let shown = harness.run(until: { window.displayedDocumentURL?.lastPathComponent == "Swift.swiftinterface" })
            #expect(shown)
            for _ in 0..<60 { harness.step() }
            _ = harness.sleeps(for: 0.3, within: 1)
            #expect(window.openFolder == project)
            window.navigate(back: true)
            let returned = harness.run(until: { window.displayedDocumentURL?.lastPathComponent == "main.js" }, limit: 3)
            #expect(returned)
            #expect(window.openFolder == project)
        }
    }

    @Test(.timeLimit(.minutes(5))) func recentProjectsScroll() throws {
        let size = CGSize(width: 800, height: 420)
        guard let harness = try WindowHarness(size: size) else { return }
        let welcome = WelcomeView(renderer: try #require(harness.context.textRenderer), onOpen: {}, onRecent: { _ in })
        welcome.setRecent((1...10).map { "/Projects/Project \($0)" })
        harness.context.root = welcome
        welcome.frame = CGRect(origin: .zero, size: size)
        harness.step()
        let scroll = try #require(all(ScrollViewWidget.self, in: welcome).first)
        #expect(scroll.absoluteFrame.maxY <= size.height)
        #expect(scroll.contentSize.height > scroll.bounds.height)
        let point = CGPoint(x: scroll.absoluteFrame.midX, y: scroll.absoluteFrame.midY)
        _ = harness.context.inputHandler.handleScroll(at: point, delta: CGPoint(x: 0, y: 5_000))
        harness.step()
        harness.shot("welcome")
        #expect(abs(scroll.contentOffset.y - (scroll.contentSize.height - scroll.bounds.height)) < 1)
    }

    @Test(.timeLimit(.minutes(5))) func markdownDividerMoves() throws {
        let text = (1...80).map { "## Heading \($0)\n\nSome text of the paragraph." }.joined(separator: "\n\n")
        try open(["a.md": Data(text.utf8)], show: "a.md") { harness, _ in
            let input = harness.context.inputHandler
            let pane = try #require(all(MarkdownPane.self, in: harness.window.root).first)
            let divider = try #require(all(MarkdownDivider.self, in: pane).first)
            let width = pane.bounds.width
            #expect(abs(pane.splitFraction - 0.5) < 0.45)
            @MainActor func drag(to x: CGFloat) {
                let start = CGPoint(x: divider.absoluteFrame.minX + 3, y: divider.absoluteFrame.midY)
                input.handlePointerDown(PointerEvent(position: start), viewportSize: Self.size)
                for step in 1...5 {
                    input.handlePointerMoved(PointerEvent(position: CGPoint(x: start.x + (x - start.x) * CGFloat(step) / 5, y: start.y)))
                    harness.step()
                }
                input.handlePointerUp(PointerEvent(position: CGPoint(x: x, y: start.y)))
                harness.step()
            }
            let left = pane.absoluteFrame.minX
            drag(to: left + width * 0.3)
            #expect(abs(pane.splitFraction - 0.3) < 0.01)
            harness.shot("markdown-split")
            drag(to: left - 200)
            #expect(abs(pane.splitFraction * width - MarkdownPane.minimumSide) < 1)
        }
    }

    @Test(.timeLimit(.minutes(5))) func pdfIsDrawnAsSheets() throws {
        let data = NSMutableData()
        var a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
        let pdf = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &a4, nil))
        for size in [CGSize(width: 595, height: 842), CGSize(width: 842, height: 595), CGSize(width: 420, height: 595)] {
            var box = CGRect(origin: .zero, size: size)
            pdf.beginPage(mediaBox: &box)
            pdf.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
            pdf.fill(CGRect(x: 40, y: size.height - 90, width: size.width - 80, height: 40))
            pdf.endPage()
        }
        pdf.closePDF()
        try open(["a.pdf": data as Data], show: "a.pdf") { harness, _ in
            let pages = try #require(all(PDFPages.self, in: harness.window.root).first)
            let rendered = harness.run(until: { pages.count == 3 && pages.sheets.allSatisfy { $0.image != nil } }, limit: 10)
            #expect(rendered)
            harness.step()
            let frames = pages.sheets.map(\.frame)
            #expect(frames.map { Int($0.width) } == [565, 800, 399])
            #expect(abs(frames[0].height - 800) < 2)
            #expect(frames[1].minY - frames[0].maxY == PDFPages.gap)
            #expect(Set(frames.map { Int($0.midX) }).count <= 2)
            harness.shot("pdf")
        }
    }
}
#endif
