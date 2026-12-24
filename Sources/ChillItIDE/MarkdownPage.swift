import AlloyApp
import ChillItCore
import Foundation

/// Markdown to read, such as the description of a pull request, looking like the answers in the chat.
final class MarkdownPage: Widget {
    private let scroll = ScrollViewWidget()
    private let stack: Stack

    init(renderer: TextRenderer) {
        let strong = FontRegistry.shared.renderer(for: .custom("semibold")) ?? renderer
        stack = Stack(ChatFonts(text: renderer, strong: strong, code: FontRegistry.shared.renderer(for: .mono) ?? renderer))
        super.init()
        clipsToBounds = true
        scroll.setContent(stack)
        addChild(scroll)
    }

    func show(_ text: String) {
        guard text != stack.text else { return }
        stack.show(text)
        scroll.contentOffset = .zero
        setNeedsLayout()
    }

    /// Links show their text, and the boxes of a task list whether they are checked.
    static func prepared(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?m)^(\s*)[-*] \[[xX]\] "#, with: "$1- ✓ ", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^(\s*)[-*] \[ \] "#, with: "$1- ○ ", options: .regularExpression)
            .replacingOccurrences(of: #"!?\[([^\]\n]+)\]\([^)\n]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: "", options: .regularExpression)
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }
    override func environmentDidChange() { super.environmentDidChange(); setNeedsLayout() }

    override func layoutSubviews() {
        scroll.frame = bounds
        scroll.layout()
    }

    private final class Stack: Widget {
        private(set) var text = ""
        private let fonts: ChatFonts
        private var parts: [Widget] = []

        init(_ fonts: ChatFonts) {
            self.fonts = fonts
            super.init()
        }

        func show(_ text: String) {
            self.text = text
            for part in parts { part.removeFromParent() }
            parts = AIContextBuilder.parseResponseSegments(text).map { segment in
                switch segment {
                case .text(let text):
                    let prose = ChatProse(fonts: fonts, metrics: .panel)
                    prose.show(MarkdownPage.prepared(text))
                    return prose
                case .code(let language, let code):
                    let block = ChatCodeBlock(fonts: fonts, metrics: .panel, language: language, code: code, isOnlyCopied: true)
                    block.onCopy = { [weak self] in self?.resolvedInputHandler?.platform.clipboardString = code }
                    return block
                }
            }
            for part in parts { addChild(part) }
            setNeedsLayout()
        }

        private func arrange(_ width: CGFloat, _ body: (Widget, CGRect) -> Void) -> CGFloat {
            var y: CGFloat = 12
            for part in parts {
                let size = part.sizeThatFits(CGSize(width: width - 28, height: .infinity))
                body(part, CGRect(x: 14, y: y, width: width - 28, height: size.height))
                y += size.height + 10
            }
            return y + 2
        }

        override func sizeThatFits(_ proposed: CGSize) -> CGSize {
            CGSize(width: proposed.width, height: arrange(proposed.width) { _, _ in })
        }

        override func layoutSubviews() {
            _ = arrange(bounds.width) { part, frame in
                part.frame = frame
                part.layout()
            }
        }
    }
}
