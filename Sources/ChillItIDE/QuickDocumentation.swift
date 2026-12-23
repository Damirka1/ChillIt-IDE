import AlloyApp
import ChillItCore
import Foundation
import Synchronization

/// Quick Documentation, by shortcut or when the pointer rests on a name.
/// A language server answers first; the comment above the declaration fills what it leaves out,
/// and is the only source for languages without a server.
@MainActor
final class QuickDocumentationController {
    struct Target {
        var id: String
        var url: URL
        var language: SourceLanguage
        var lines: [String]
        var line: Int
        var column: Int
        var name: String
        /// Bottom left corner of the name in the window.
        var anchor: CGPoint
    }

    private struct Lookup {
        let target: Target
        let explicit: Bool
        var hoverRequest: Int?
        var definitionRequest: Int?
        var search: Int?
        /// The server's answer waiting for the comment at the declaration.
        var answer: String?
        var deadline: Date
    }

    private final class SearchInbox: Sendable {
        let results = Mutex<[(ticket: Int, found: SymbolDocumentation?)]>([])
        /// Searches with another number stop.
        let current = Mutex<Int>(0)
    }

    var fileIndex: () -> WorkspaceFileIndex? = { nil }
    /// Unsaved text wins over the file on disk.
    var openLines: (URL) -> [String]? = { _ in nil }
    var onNothingFound: () -> Void = {}

    private let renderer: TextRenderer
    private weak var hostRoot: Widget?
    private let services: LanguageServices
    private let wake: @Sendable () -> Void
    private let inbox = SearchInbox()
    private let queue = DispatchQueue(label: "ChillItIDE.quickDocumentation", qos: .userInitiated)

    private var pending: (target: Target, fireAt: Date)?
    private var lookup: Lookup?
    private var shown: (target: Target, explicit: Bool)?
    private(set) var popup: QuickDocumentationPopup?
    private var dismissAt: Date?
    private var nextTicket = 0

    static let delay: TimeInterval = 0.45
    private static let grace: TimeInterval = 0.3
    private static let patience: TimeInterval = 2

    var isVisible: Bool { popup != nil }
    /// When `tick` has something to do next.
    var deadline: Date? { [pending?.fireAt, dismissAt, lookup?.deadline].compactMap { $0 }.min() }

    init(renderer: TextRenderer, hostRoot: Widget, services: LanguageServices, wake: @escaping @Sendable () -> Void) {
        self.renderer = renderer
        self.hostRoot = hostRoot
        self.services = services
        self.wake = wake
    }

    /// The pointer is over `target`; nil: over no name, or hints are off right now.
    func hover(_ target: Target?, at point: CGPoint?) {
        // Opened by the shortcut: closes by a key or a click, not by moving the pointer.
        if shown?.explicit == true || lookup?.explicit == true { return }
        if let popup, popup.isPointerInside || point.map(popup.isNear) == true {
            pending = nil
            dismissAt = nil
            return
        }
        guard let target else {
            pending = nil
            cancelLookup()
            scheduleDismiss()
            return
        }
        if let shown, Self.isSame(shown.target, target) {
            pending = nil
            dismissAt = nil
            return
        }
        scheduleDismiss()
        if let lookup {
            if Self.isSame(lookup.target, target) { return }
            cancelLookup()
        }
        if let pending, Self.isSame(pending.target, target) { return }
        pending = (target, Date().addingTimeInterval(Self.delay))
    }

    /// By shortcut: at once, and says so when there is nothing to show.
    func show(_ target: Target) {
        dismiss()
        start(target, explicit: true)
    }

    func dismiss() {
        popup?.removeFromParent()
        if popup != nil { hostRoot?.setNeedsLayout() }
        popup = nil
        shown = nil
        pending = nil
        dismissAt = nil
        cancelLookup()
    }

    func tick(displayedID: String?) {
        if let id = shown?.target.id ?? lookup?.target.id ?? pending?.target.id, id != displayedID { dismiss() }
        if popup?.isPointerInside == true { dismissAt = nil }
        if let deadline = dismissAt, Date() >= deadline { closePopup() }
        if let due = pending, Date() >= due.fireAt {
            pending = nil
            start(due.target, explicit: false)
        }
        for result in inbox.results.withLock({ results in defer { results = [] }; return results }) where lookup?.search == result.ticket {
            finish(result.found?.markdown)
        }
        if let lookup, Date() >= lookup.deadline {
            if let answer = lookup.answer { finish(answer) } else if lookup.search == nil { searchSources() } else { finish(nil) }
        }
    }

    func receiveHover(_ request: Int, _ text: String?) -> Bool {
        guard let lookup, lookup.hoverRequest == request else { return false }
        self.lookup?.hoverRequest = nil
        guard let text, case let sections = DocumentationSections(text), !sections.sections.isEmpty else {
            searchSources()
            return true
        }
        let target = lookup.target
        guard !sections.hasProse, let definition = services.definition(id: target.id, line: target.line, column: target.column,
                                                                        lineText: target.lines[target.line]) else {
            finish(text)
            return true
        }
        self.lookup?.answer = text
        self.lookup?.definitionRequest = definition
        self.lookup?.deadline = Date().addingTimeInterval(Self.patience)
        return true
    }

    func receiveDefinition(_ request: Int, _ definition: DefinitionTarget) -> Bool {
        guard let lookup, lookup.definitionRequest == request else { return false }
        guard let answer = lookup.answer else { return true }
        if case .files(let locations) = definition, let location = locations.first,
           let lines = openLines(location.url) ?? Self.read(location.url) {
            let comment = DocComment.documentation(at: location.line, in: lines,
                                                   language: SourceLanguage(fileName: location.url.lastPathComponent)).text
            finish(comment.isEmpty ? answer : answer + "\n\n" + comment)
        } else {
            finish(answer)
        }
        return true
    }

    // MARK: -

    private static func isSame(_ a: Target, _ b: Target) -> Bool {
        a.id == b.id && a.line == b.line && a.column == b.column && a.name == b.name
    }

    private func start(_ target: Target, explicit: Bool) {
        lookup = Lookup(target: target, explicit: explicit, deadline: Date().addingTimeInterval(Self.patience))
        lookup?.hoverRequest = services.hover(id: target.id, line: target.line, column: target.column, lineText: target.lines[target.line])
        if lookup?.hoverRequest == nil { searchSources() }
        hostRoot?.requestAnimationTick()
    }

    private func cancelLookup() {
        lookup = nil
        inbox.current.withLock { $0 = 0 }
    }

    /// This file first, then the project's files of the same language.
    private func searchSources() {
        guard let target = lookup?.target else { return }
        nextTicket += 1
        let ticket = nextTicket
        lookup?.search = ticket
        lookup?.hoverRequest = nil
        lookup?.deadline = Date().addingTimeInterval(10)
        inbox.current.withLock { $0 = ticket }
        let family = Self.family(target.url)
        let own = target.url.standardizedFileURL.path
        let files = (fileIndex()?.entries ?? []).map(\.url)
        queue.async { [inbox, wake] in
            func isCurrent() -> Bool { inbox.current.withLock { $0 == ticket } }
            var found = DocComment.find(target.name, in: target.lines, language: target.language, near: target.line)
            if found == nil {
                for url in files where family.contains(url.pathExtension.lowercased()) && url.standardizedFileURL.path != own {
                    guard isCurrent() else { return }
                    guard let lines = Self.read(url, containing: target.name),
                          let match = DocComment.find(target.name, in: lines, language: SourceLanguage(fileName: url.lastPathComponent)) else { continue }
                    if found == nil { found = match }
                    if !match.text.isEmpty { found = match; break }
                }
            } else if found?.line == target.line, found?.text.isEmpty == true {
                // Nothing to add to the line the pointer is on.
                found = nil
            }
            inbox.results.withLock { $0.append((ticket, found)) }
            wake()
        }
    }

    /// Files a declaration may live in, seen from `url`.
    nonisolated static func family(_ url: URL) -> Set<String> {
        let ext = url.pathExtension.lowercased()
        let families: [Set<String>] = [
            ["c", "cc", "cpp", "cxx", "h", "hh", "hpp", "hxx", "m", "mm"], ["js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx", "vue", "svelte"],
            ["kt", "kts", "java"], ["py", "pyi"], ["css", "scss", "sass", "less"], ["sql", "ddl", "psql"], ["sh", "bash", "zsh"]
        ]
        return families.first { $0.contains(ext) } ?? [ext]
    }

    nonisolated private static func read(_ url: URL, containing name: String? = nil) -> [String]? {
        guard url.isFileURL, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 2_000_000,
              let data = try? Data(contentsOf: url) else { return nil }
        if let name, data.range(of: Data(name.utf8)) == nil { return nil }
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    private func finish(_ markdown: String?) {
        guard let lookup else { return }
        cancelLookup()
        guard let markdown, case let sections = DocumentationSections(markdown), !sections.sections.isEmpty else {
            if lookup.explicit { onNothingFound() }
            return
        }
        closePopup()
        let popup = QuickDocumentationPopup(renderer: renderer, anchor: lookup.target.anchor, sections: sections.sections,
                                            language: lookup.target.language)
        self.popup = popup
        shown = (lookup.target, lookup.explicit)
        hostRoot?.addChild(popup)
        hostRoot?.setNeedsLayout()
    }

    private func closePopup() {
        dismissAt = nil
        shown = nil
        guard let popup else { return }
        popup.removeFromParent()
        self.popup = nil
        hostRoot?.setNeedsLayout()
    }

    private func scheduleDismiss() {
        guard popup != nil, dismissAt == nil else { return }
        dismissAt = Date().addingTimeInterval(Self.grace)
        hostRoot?.requestAnimationTick()
    }
}

/// The floating card: highlighted signature, then the text. Long documentation scrolls.
final class QuickDocumentationPopup: Widget {
    private let anchor: CGPoint
    private let shadow = ShadowWidget()
    private let border = RectangleWidget()
    private let card = RectangleWidget()
    private let scroll = ScrollViewWidget()
    private let content: QuickDocumentationContent
    private(set) var isPointerInside = false
    private(set) var cardFrame = CGRect.zero
    private static let maxWidth: CGFloat = 560
    private static let maxHeight: CGFloat = 340

    init(renderer: TextRenderer, anchor: CGPoint, sections: [DocumentationSections.Section], language: SourceLanguage) {
        self.anchor = anchor
        content = QuickDocumentationContent(renderer: renderer, sections: sections, language: language)
        super.init()
        for widget in [shadow, border, card] as [Widget] { widget.isHitTestVisible = false; addChild(widget) }
        scroll.setContent(content)
        addChild(scroll)
    }

    var plainText: String { content.plainText }

    /// The way from the name to the card, with a little slack.
    func isNear(_ point: CGPoint) -> Bool { cardFrame.insetBy(dx: -6, dy: -8).contains(point) }

    override var wantsHover: Bool { true }
    override func hoverBegan() { isPointerInside = true }
    override func hoverEnded() { isPointerInside = false }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }
    override func hitTest(_ point: CGPoint) -> Widget? {
        guard cardFrame.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }
    override func touchBegan(at localPoint: CGPoint) -> Bool { true }

    override func layoutSubviews() {
        let palette = ChillPalette.of(theme)
        let isDark = palette.island == ChillPalette.dark.island
        let limit = min(Self.maxWidth, bounds.width - 16)
        let width = min(limit, max(180, content.idealWidth + 2))
        let full = content.sizeThatFits(CGSize(width: width - 2, height: 0)).height + 2
        let lineHeight: CGFloat = 24
        let below = bounds.height - anchor.y - 12, above = anchor.y - lineHeight - 12
        let goesBelow = full <= below || below >= above
        let height = min(full, Self.maxHeight, max(60, goesBelow ? below : above)).rounded(.up)
        cardFrame = CGRect(x: min(max(8, anchor.x), max(8, bounds.width - width - 8)).rounded(),
                           y: (goesBelow ? anchor.y + 4 : anchor.y - lineHeight - height).rounded(), width: width.rounded(.up), height: height)
        shadow.frame = cardFrame
        shadow.cornerRadius = 8
        shadow.blurRadius = 16
        shadow.offsetY = 4
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.42 : 0.16)
        border.frame = cardFrame
        border.cornerRadius = 8
        border.color = palette.border
        card.frame = cardFrame.insetBy(dx: 1, dy: 1)
        card.cornerRadius = 7
        card.color = palette.overlay
        scroll.frame = card.frame
        scroll.setNeedsLayout()
        scroll.layout()
    }
}

private final class QuickDocumentationContent: Widget {
    private let sections: [DocumentationSections.Section]
    private let language: SourceLanguage
    private var blocks: [(text: TextWidget, isCode: Bool)] = []
    private let divider = RectangleWidget()
    private static let inset = CGSize(width: 14, height: 11)
    private static let gap: CGFloat = 12

    init(renderer: TextRenderer, sections: [DocumentationSections.Section], language: SourceLanguage) {
        self.sections = sections
        self.language = language
        super.init()
        addChild(divider)
        for section in sections {
            let isCode = if case .code = section { true } else { false }
            let text = TextWidget(textRenderer: isCode ? FontRegistry.shared.renderer(for: .mono) ?? renderer : renderer)
            text.wrapsContent = true
            text.fontSize = isCode ? 12 : 13
            blocks.append((text, isCode))
            addChild(text)
        }
    }

    var plainText: String {
        sections.map { switch $0 { case .code(let text, _), .text(let text): text } }.joined(separator: "\n")
    }

    /// The theme reaches a widget only once it is in the window, so the colours are chosen at layout.
    private var styled: SIMD4<Float>?

    private func restyle() {
        let palette = ChillPalette.of(theme)
        guard styled != palette.island else { return }
        styled = palette.island
        divider.color = palette.border
        for (section, block) in zip(sections, blocks) {
            block.text.color = palette.text
            switch section {
            case .code(let code, let tag):
                let language = Self.language(tag) ?? language
                var spans: [TextSpan] = []
                for (index, line) in code.components(separatedBy: "\n").enumerated() {
                    if index > 0 { spans.append(TextSpan("\n")) }
                    spans += SyntaxTokenizer.tokenize(line, language: language).map { TextSpan($0.text, color: palette.syntax[$0.role] ?? palette.text) }
                }
                block.text.spans = spans
            case .text(let text):
                block.text.spans = text.components(separatedBy: "`").enumerated().filter { !$0.element.isEmpty }.map {
                    TextSpan($0.element, color: $0.offset % 2 == 1 ? palette.syntax[.function] ?? palette.text : palette.text)
                }
            }
        }
    }

    private static func language(_ tag: String) -> SourceLanguage? {
        if tag.isEmpty { return nil }
        if let known = SourceLanguage(rawValue: tag) { return known }
        let named = SourceLanguage(fileName: "x." + (["c#": "cs", "c++": "cpp"][tag] ?? tag))
        return named == .plainText ? nil : named
    }

    /// Wide enough for the longest line, so short hints stay small.
    var idealWidth: CGFloat {
        restyle()
        return (blocks.map { $0.text.sizeThatFits(.zero).width }.max() ?? 0).rounded(.up) + Self.inset.width * 2 + 2
    }

    private func heights(_ width: CGFloat) -> [CGFloat] {
        blocks.map { $0.text.sizeThatFits(CGSize(width: width - Self.inset.width * 2, height: 0)).height.rounded(.up) }
    }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: proposed.width, height: heights(proposed.width).reduce(Self.inset.height * 2 - Self.gap) { $0 + $1 + Self.gap })
    }
    override func layoutSubviews() {
        var y = Self.inset.height
        divider.frame = .zero
        for (index, (block, height)) in zip(blocks, heights(bounds.width)).enumerated() {
            block.text.frame = CGRect(x: Self.inset.width, y: y, width: bounds.width - Self.inset.width * 2, height: height)
            block.text.layout()
            y += height + Self.gap
            if index == 0, block.isCode, blocks.count > 1 {
                divider.frame = CGRect(x: 0, y: y - Self.gap / 2, width: bounds.width, height: 1)
            }
        }
    }
}
