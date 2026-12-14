import AlloyApp
import ChillItCore
import Foundation

/// Only the displayed editor owns live counts. Request IDs are shared with
/// Find Usages, so replies from an earlier document cannot populate a new one.
@MainActor
final class UsageLenses {
    private var outline: Int?
    private var symbols: [LSPSymbol]?
    private var pending: [Int: Int] = [:]
    private var results: [Int: [LSPLocation]] = [:]
    private var failed: Set<Int> = []
    private weak var editor: CodeEditorWidget?
    private var renderNeeded = false
    private var scanned: ClosedRange<Int>?
    private var after = Date.distantPast
    var onSelect: ((String, [LSPLocation]) -> Void)?

    func reset() {
        editor?.setLineHeaders([])
        editor = nil
        outline = nil
        symbols = nil
        pending.removeAll()
        results.removeAll()
        failed.removeAll()
        renderNeeded = false
        scanned = nil
        after = Date().addingTimeInterval(0.35)
    }

    var waiting: Bool { Date() < after }

    func receive(_ request: Int, symbols items: [LSPSymbol]) -> Bool {
        guard outline == request else { return false }
        outline = nil
        symbols = items.filter(\.showsUsageCount)
        return true
    }

    func receive(_ request: Int, locations: [LSPLocation]?) {
        guard let index = pending.removeValue(forKey: request) else { return }
        if let locations {
            results[index] = locations
            renderNeeded = true
        } else {
            failed.insert(index)
        }
    }

    func update(id: String, editor: CodeEditorWidget, services: LanguageServices, renderer: TextRenderer) {
        guard !waiting, services.supportsUsageCounts(id: id) else { return }
        self.editor = editor
        guard let symbols else {
            if outline == nil { outline = services.symbols(id: id) }
            return
        }
        if renderNeeded {
            renderNeeded = false
            let rows = Dictionary(grouping: results.keys.sorted(), by: { symbols[$0].line })
            editor.setLineHeaders(Set(rows.keys)) { [weak self, weak editor] line in
                guard let self, let editor, editor.lines.indices.contains(line) else { return Widget() }
                let indent = editor.lines[line].prefix(while: { $0.isWhitespace }).count
                let row = UsageRow(inset: editor.gutterWidth + 10 + CGFloat(indent) * CGFloat(editor.fontSize) * 0.6)
                let indices = rows[line] ?? []
                for index in indices {
                    guard let locations = self.results[index] else { continue }
                    let name = symbols[index].name
                    let prefix = indices.count > 1 ? name + " · " : ""
                    let title = prefix + "\(locations.count) " + (locations.count == 1 ? "usage" : "usages")
                    row.addLink(BalloonLinkButton(renderer, title: title, fontSize: 11) { [weak self] in
                        self?.onSelect?(name, locations)
                    })
                }
                return row
            }
        }
        guard pending.count < 2, editor.bounds.height > 0 else { return }
        let top = Int(editor.topVisibleSourceLine)
        let visible = max(0, top - 4)...(top + Int(editor.bounds.height / max(1, editor.lineHeight)) + 4)
        guard scanned != visible else { return }
        for (index, symbol) in symbols.enumerated() where visible.contains(symbol.line) {
            guard results[index] == nil, !failed.contains(index), !pending.values.contains(index),
                  let request = services.countUsages(id: id, symbol: symbol) else { continue }
            pending[request] = index
            if pending.count == 2 { return }
        }
        scanned = visible
    }
}

private final class UsageRow: Widget {
    private let inset: CGFloat
    private var links: [BalloonLinkButton] = []

    init(inset: CGFloat) {
        self.inset = inset
        super.init()
    }

    func addLink(_ link: BalloonLinkButton) {
        links.append(link)
        addChild(link)
    }

    override func layoutSubviews() {
        var x = inset
        for link in links {
            let width = link.sizeThatFits(bounds.size).width + 4
            link.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
            link.layout()
            x += width + 12
        }
    }
}
