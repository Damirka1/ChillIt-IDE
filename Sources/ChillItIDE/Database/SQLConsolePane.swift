import AlloyApp
import ChillItCore
import Foundation

final class SQLConsolePane: Widget {
    let worker: DatabaseWorker
    let editor: CodeEditorWidget
    var profile: DBProfile { worker.profile }
    var presentMenu: DatabaseWorkspace.Menu = { _,_,_ in }
    var catalog: () -> [DBTable] = { [] }
    var onSchemaChange: () -> Void = {}
    var onSave: (String, @escaping () -> Void) -> Void = { _,_ in }
    var onAI: (String) -> Void = { _ in }
    var onFocus: (CodeEditorWidget) -> Void = { _ in }
    var submit: (DatabaseRequest) -> Void = { _ in }
    var protected: Bool { running || inTransaction || grid.hasPendingEdits || editor.textRevision != cleanRevision }
    var grid: DBResultGrid { output.grid }
    private let table: DBTable?
    private let output: SQLResultsPane
    private let split: SplitViewWidget
    private let background = Surface(.editor)
    private let line = Surface(.divider)
    private let run = IconButton(.play, glyph: "run", accessibility: L("Run statement")) {}
    private let script = IconButton(.play, glyph: "tool-run", accessibility: L("Run script")) {}
    private let stop = IconButton(.stop, accessibility: L("Stop")) {}
    private let historyButton = IconButton(.refresh, glyph: "history", accessibility: L("Query history")) {}
    private let more = IconButton(.settings, glyph: "more-vertical", accessibility: L("More actions")) {}
    private let target: Label
    private let transaction: TextButton
    private let ai: TextButton
    private var running = false
    private var manual = false
    private var inTransaction = false
    private var active: DatabaseRequest?
    private var history: [String] = []
    private var lastError: String?
    private var cleanRevision: UInt64
    private var preview = false

    init(renderer: TextRenderer, worker: DatabaseWorker, sql: String, table: DBTable?) {
        self.worker = worker
        self.table = table
        let profile = worker.profile
        let initial = table.map { profile.engine.preview($0, limit: 1001) } ?? sql
        editor = CodeEditorWidget(textRenderer: FontRegistry.shared.renderer(for: .mono) ?? renderer, text: initial)
        cleanRevision = editor.textRevision
        output = SQLResultsPane(renderer)
        split = SplitViewWidget(axis: .vertical, fraction: table == nil ? 0.56 : 0.22, first: editor, second: output)
        split.minFirst = 60
        split.minSecond = 110
        split.dividerThickness = 6
        split.dividerLineThickness = 1
        target = Label(renderer, size: 12, role: .secondary)
        transaction = TextButton(renderer, L("Auto")) {}
        ai = TextButton(renderer, L("Ask AI")) {}
        super.init()
        clipsToBounds = true
        for child in [background, target, run, script, stop, transaction, ai, historyButton, more, line, split] as [Widget] {
            addChild(child)
        }
        editor.highlighter = Self.highlighter(profile.engine)
        editor.onContextMenu = { [weak self] point in self?.actions(at: point) }
        run.onPress = { [weak self] in self?.execute(all: false) }
        script.onPress = { [weak self] in self?.execute(all: true) }
        stop.onPress = { [weak self] in self?.cancel() }
        transaction.onPress = { [weak self] in self?.transactionMenu() }
        ai.onPress = { [weak self] in self?.aiMenu() }
        historyButton.onPress = { [weak self] in self?.historyMenu() }
        more.onPress = { [weak self] in self?.actions() }
        grid.onMessage = { [weak self] in self?.output.status($0) }
        grid.onApply = { [weak self] changes in self?.apply(changes) }
    }

    static func highlighter(_ engine: DBEngine) -> SyntaxHighlighter {
        { line, theme in
            SQLScript.tokens(line, engine: engine).map { token in
                let color: SIMD4<Float>
                switch token.kind {
                case .comment: color = theme.textSecondary
                case .quoted: color = theme.success
                case .number: color = theme.info
                case .word where SQLScript.keywords.contains(token.text.uppercased()): color = theme.accent
                default: color = theme.textPrimary
                }
                return TextSpan(token.text, color: color)
            }
        }
    }

    private func menu(_ source: Widget, _ items: [DropdownMenuOverlay.Item], width: CGFloat = 270) {
        let box = source.absoluteFrame
        presentMenu(CGPoint(x: box.minX, y: box.maxY + 3), width, items)
    }

    func save() {
        let revision = editor.textRevision
        onSave(editor.text) { [weak self] in self?.cleanRevision = revision }
    }

    func loadTable() {
        guard let table, !running, !grid.hasPendingEdits else { return }
        start(.run([profile.engine.preview(table, limit: 1001)]), preview: true)
    }

    private func actions(at point: CGPoint? = nil) {
        var items: [DropdownMenuOverlay.Item] = [
            .action(icon: .play, title: L("Run statement"), shortcut: ShortcutLabel.text("Ctrl+Enter"), enabled: !running) { [weak self] in self?.execute(all: false) },
            .action(icon: .play, title: L("Run script"), shortcut: ShortcutLabel.text("Ctrl+Shift+Enter"), enabled: !running) { [weak self] in self?.execute(all: true) },
            .action(icon: .code, title: L("Complete SQL"), shortcut: ShortcutLabel.text("Ctrl+Space")) { [weak self] in self?.complete() },
            .action(icon: .file, title: L("Save SQL as…")) { [weak self] in self?.save() }
        ]
        if table != nil {
            items.append(.action(icon: .refresh, title: L("Reload table"), enabled: !running) { [weak self] in self?.loadTable() })
        }
        if editor.textRevision != cleanRevision {
            items.append(.action(icon: .close, title: L("Allow closing without saving")) { [weak self] in
                if let self { self.cleanRevision = self.editor.textRevision }
            })
        }
        if let point { presentMenu(point, 290, items) } else { menu(more, items, width: 290) }
    }

    private func historyMenu() {
        var items: [DropdownMenuOverlay.Item] = history.map { sql in
            .action(title: String(sql.replacingOccurrences(of: "\n", with: " ").prefix(60))) { [weak self] in
                guard let self else { return }
                self.editor.insertString(sql)
                self.onFocus(self.editor)
            }
        }
        if items.isEmpty { items.append(.action(title: L("No queries yet"), enabled: false) {}) }
        else {
            items.append(.separator)
            items.append(.action(icon: .trash, title: L("Clear history")) { [weak self] in self?.history.removeAll() })
        }
        menu(historyButton, items, width: 380)
    }

    private func aiMenu() {
        menu(ai, DatabaseAIAction.allCases.map { action in
            .action(title: action.title) { [weak self] in
                guard let self else { return }
                let sql = self.editor.selectedText.isEmpty ? self.editor.text : self.editor.selectedText
                self.onAI(action.draft(engine: self.profile.engine, table: self.table, sql: sql, error: self.lastError))
            }
        })
    }

    private func transactionMenu() {
        let unlocked = !running && !grid.hasPendingEdits
        menu(transaction, [
            .action(icon: manual ? nil : .check, title: L("Auto-commit"), enabled: unlocked && !inTransaction) { [weak self] in self?.start(.manual(false)) },
            .action(icon: manual ? .check : nil, title: L("Manual transaction"), enabled: unlocked && !inTransaction) { [weak self] in self?.start(.manual(true)) },
            .separator,
            .action(icon: .check, title: "Commit", enabled: unlocked && inTransaction) { [weak self] in self?.start(.commit) },
            .action(icon: .refresh, title: "Rollback", enabled: unlocked && inTransaction) { [weak self] in self?.start(.rollback) }
        ])
    }

    func complete() {
        let line = String(editor.lines[editor.cursorLine].prefix(editor.cursorColumn))
        let prefix = String(line.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed())
        let context = line.dropLast(prefix.count)
        let qualifier = context.last == "." ? String(context.dropLast().reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed()) : ""
        var names = Set<String>()
        let all = catalog()
        if qualifier.isEmpty {
            names.formUnion(SQLScript.keywords)
            for t in all { names.insert(t.name); names.insert(t.schema) }
        }
        let tokens = SQLScript.tokens(editor.text, engine: profile.engine).filter { $0.kind == .word }.map { $0.text.lowercased() }
        let referenced = Set(tokens)
        var owners: Set<String> = [qualifier.lowercased()]
        if !qualifier.isEmpty {
            for index in tokens.indices where index > 0 && tokens[index] == qualifier.lowercased() {
                let back = tokens[index - 1] == "as" && index > 1 ? 2 : 1
                owners.insert(tokens[index - back])
            }
        }
        for t in all {
            if qualifier.isEmpty ? referenced.contains(t.name.lowercased()) : owners.contains(t.name.lowercased()) {
                names.formUnion(t.columns.map(\.name))
            }
            if !qualifier.isEmpty && qualifier.lowercased() == t.schema.lowercased() { names.insert(t.name) }
        }
        let matches = names.filter { !$0.isEmpty && $0.lowercased().hasPrefix(prefix.lowercased()) }.sorted().prefix(50)
        guard !matches.isEmpty else { output.status(L("No suggestions")); return }
        let caret = editor.caretRect(for: editor.caretIndex)
        let point = CGPoint(x: editor.absoluteFrame.minX + caret.minX, y: editor.absoluteFrame.minY + caret.maxY)
        presentMenu(point, 260, matches.map { word in
            .action(title: word) { [weak self] in
                guard let self else { return }
                let editor = self.editor
                let start = CodePosition(line: editor.cursorLine, column: max(0, editor.cursorColumn - prefix.count))
                editor.select(from: start, to: CodePosition(line: editor.cursorLine, column: editor.cursorColumn))
                editor.insertString(word)
                self.onFocus(editor)
            }
        })
    }

    func execute(all: Bool) {
        guard !running else { return }
        guard !grid.hasPendingEdits else { output.status(L("Apply or discard grid edits first."), error: true); return }
        let selection = !all && !editor.selectedText.isEmpty
        let script = SQLScript(selection ? editor.selectedText : editor.text, engine: profile.engine)
        let statements = (selection || all) ? script.statements : [script.current(at: editor.caretIndex)].compactMap { $0 }
        guard !statements.isEmpty else { output.status(L("No SQL to execute")); return }
        let sql = statements.map(\.sql)
        let warnings = Set(statements.flatMap(\.warnings))
        if profile.readOnly && profile.engine != .sqlite && !sql.allSatisfy({ profile.engine.isReadQuery($0) }) {
            output.status(L("This connection is read-only."), error: true)
            return
        }
        if warnings.isEmpty {
            start(.run(sql))
        } else {
            menu(run, [
                .action(icon: .warning, title: profile.name + " · " + warnings.sorted().joined(separator: ", "), enabled: false) {},
                .action(icon: .play, title: L("Run potentially destructive SQL")) { [weak self] in self?.start(.run(sql)) },
                .action(icon: .close, title: L("Cancel")) {}
            ], width: 330)
        }
    }

    private func apply(_ changes: [DBRowChange]) {
        guard let table, !running, !profile.readOnly else { grid.endApplying(success: false); return }
        do {
            start(.apply(try DBGridEdits.statements(for: changes, table: table, engine: profile.engine)))
        } catch {
            grid.endApplying(success: false)
            output.status(error.localizedDescription, error: true)
        }
    }

    func cancel() {
        guard running else { return }
        worker.cancel()
        output.status(L("Cancelling…"))
    }

    private func start(_ request: DatabaseRequest, preview: Bool = false) {
        guard !running else { return }
        running = true
        active = request
        self.preview = preview
        grid.isHitTestVisible = false
        output.status(L("Running…"))
        setNeedsLayout()
        submit(request)
    }

    func finish(_ reply: DatabaseResponse) {
        guard let request = active else { return }
        active = nil
        running = false
        grid.isHitTestVisible = true
        inTransaction = reply.transaction
        manual = reply.manual
        lastError = reply.error
        transaction.title = (manual ? L("Manual") : L("Auto")) + (inTransaction ? " •" : "")
        setNeedsLayout()
        let elapsed = "\(Int(reply.duration * 1000)) ms"
        switch request {
        case .apply:
            grid.endApplying(success: reply.error == nil)
            if reply.error == nil { loadTable(); return }
        case .run(let queries):
            if !preview {
                let text = queries.joined(separator: ";\n")
                if text.utf8.count < 65536 && !text.localizedCaseInsensitiveContains("password") {
                    history.removeAll { $0 == text }
                    history.insert(text, at: 0)
                    history = Array(history.prefix(30))
                }
            }
            grid.editableTable = preview && !profile.readOnly && reply.error == nil ? table : nil
            output.show(reply.results, elapsed: elapsed)
            if !inTransaction && queries.contains(where: { sql in
                ["CREATE", "ALTER", "DROP", "RENAME"].contains(sql.prefix(while: { $0.isLetter }).uppercased())
            }) { onSchemaChange() }
        case .commit, .rollback:
            if reply.error == nil {
                onSchemaChange()
                if table != nil { loadTable(); return }
                output.status(L("Transaction finished") + " · " + elapsed)
            }
        case .manual:
            output.status(transaction.title)
        }
        if let error = reply.error { output.showError(error, elapsed: elapsed) }
    }

    override func layoutSubviews() {
        background.frame = bounds
        background.layout()
        let palette = ChillPalette.of(theme)
        run.iconTint = palette.success
        stop.iconTint = palette.danger
        run.isEnabled = !running
        script.isEnabled = !running
        stop.isEnabled = running
        let width = bounds.width
        var x: CGFloat = 6
        func place(_ widget: Widget, _ w: CGFloat) {
            widget.frame = CGRect(x: x, y: 5, width: w, height: 28)
            widget.layout()
            x += w + 2
        }
        place(run, 28)
        place(script, 28)
        place(stop, 28)
        let tx = transaction.sizeThatFits(bounds.size).width
        let aiWidth = ai.sizeThatFits(bounds.size).width
        let free = max(0, width - x - tx - aiWidth - 72)
        target.setString(profile.name + (profile.readOnly ? " · RO" : " · " + profile.engine.rawValue), truncatingTo: free)
        place(target, free)
        place(transaction, tx)
        place(ai, aiWidth)
        place(historyButton, 28)
        place(more, 28)
        line.frame = CGRect(x: 0, y: 38, width: width, height: 1)
        line.layout()
        split.frame = CGRect(x: 0, y: 39, width: width, height: max(0, bounds.height - 39))
        split.layout()
    }
}

private final class SQLResultsPane: Widget {
    let grid: DBResultGrid
    private let picker: Picker
    private let message: Label
    private let details: CodeEditorWidget
    private var results: [DBResult] = []
    private var elapsed = ""
    private var current = ""
    private var showingGrid = false

    init(_ renderer: TextRenderer) {
        grid = DBResultGrid(renderer: renderer)
        picker = Picker(textRenderer: renderer, label: "", items: [L("Output")])
        message = Label(renderer, size: 12, role: .secondary)
        details = CodeEditorWidget(textRenderer: renderer)
        details.isEditable = false
        details.showsLineNumbers = false
        details.wrapsLines = true
        details.highlighter = { line, _ in [TextSpan(line)] }
        super.init()
        for child in [picker, message, grid, details] as [Widget] { addChild(child) }
        picker.onChange = { [weak self] in self?.select($0) }
        details.text = L("Run a statement with Ctrl+Enter or a script with Ctrl+Shift+Enter.")
    }

    func status(_ text: String, error: Bool = false) {
        message.role = error ? .danger : .secondary
        current = text
        setNeedsLayout()
    }

    func show(_ results: [DBResult], elapsed: String) {
        self.results = results
        self.elapsed = elapsed
        let titles = results.indices.map { L("Result") + " \($0 + 1)" } + [L("Output")]
        let index = results.lastIndex(where: { !$0.columns.isEmpty }) ?? results.count
        picker.replaceItems(titles, selectedIndex: index)
        details.text = results.enumerated().map { index, r in
            "\(index + 1). " + summary(r)
        }.joined(separator: "\n")
        select(index)
    }

    func showError(_ error: String, elapsed: String) {
        if !grid.hasPendingEdits {
            details.text += "\n" + error
            picker.replaceItems(results.indices.map { L("Result") + " \($0 + 1)" } + [L("Output")], selectedIndex: results.count)
            showingGrid = false
        }
        status(error + " · " + elapsed, error: true)
    }

    private func summary(_ result: DBResult) -> String {
        let count = result.affected.map { L("Rows affected") + ": \($0)" } ??
            "\(result.rows.count)" + (result.truncated ? "+" : "") + " " + L("rows")
        return count + (result.lossy ? " · " + L("Some values are abbreviated") : "")
    }

    private func select(_ index: Int) {
        if grid.hasPendingEdits { return }
        showingGrid = results.indices.contains(index) && !results[index].columns.isEmpty
        if showingGrid { grid.show(results[index]) }
        let text = results.indices.contains(index) ? summary(results[index]) : L("Output")
        status(text + " · " + elapsed)
    }

    override func layoutSubviews() {
        let w = min(145, bounds.width * 0.42)
        picker.frame = CGRect(x: 8, y: 4, width: w, height: 26)
        picker.layout()
        let space = max(0, bounds.width - w - 28)
        message.setString(current, truncatingTo: space)
        message.frame = CGRect(x: w + 18, y: 4, width: space, height: 26)
        message.layout()
        let body = CGRect(x: 0, y: 35, width: bounds.width, height: max(0, bounds.height - 35))
        for widget in [grid, details] as [Widget] {
            let visible = (widget === grid) == showingGrid
            widget.isHitTestVisible = visible
            widget.frame = visible ? body : .zero
            widget.layout()
        }
    }
}
