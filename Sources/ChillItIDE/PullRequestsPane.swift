import AlloyApp
import ChillItCore
import Foundation

/// Open pull requests of the repository: the files of each on the left, what it says on the right.
final class PullRequestsPane: Widget {
    var onCollapse: () -> Void = {}
    var onRefresh: () -> Void = {}
    var onCreate: () -> Void = {}
    var onLoadFiles: (PullRequest) -> Void = { _ in }
    var onOpenFile: (PullRequest, String, String) -> Void = { _, _, _ in }
    var onCheckOut: (PullRequest) -> Void = { _ in }
    var onBrowse: (PullRequest) -> Void = { _ in }

    private struct FileID: Hashable { let number: Int, path: String }
    private(set) var requests: [PullRequest] = []
    private(set) var files: [Int: [(path: String, diff: String)]] = [:]
    private var message = ""
    private var branch = ""
    private(set) var selected: PullRequest?
    let tree: TreeViewWidget
    private let titleLabel: Label
    private let note: Label
    private let details: CodeEditorWidget
    private let create: PrimaryButton
    private let checkOut: PrimaryButton
    private let browse: PrimaryButton
    private let refreshButton: IconButton
    private let collapseButton: IconButton
    private let divider = Surface(.divider)
    private let headerDivider = Surface(.divider)

    init(renderer: TextRenderer) {
        titleLabel = Label(renderer, L("Pull Requests"), size: 13)
        note = Label(renderer, "", size: 12, role: .muted)
        tree = TreeViewWidget(textRenderer: renderer, rowHeight: 24)
        details = CodeEditorWidget(textRenderer: renderer, text: "")
        create = PrimaryButton(renderer, title: L("New Pull Request…")) {}
        checkOut = PrimaryButton(renderer, title: L("Check Out"), style: .secondary) {}
        browse = PrimaryButton(renderer, title: L("Open on GitHub"), style: .secondary) {}
        refreshButton = IconButton(.refresh, side: 24, iconSize: 14, accessibility: L("Refresh Pull Requests")) {}
        collapseButton = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide Pull Requests")) {}
        super.init()
        clipsToBounds = true
        ChillIcons.shared.style(tree)
        details.isEditable = false
        details.showsLineNumbers = false
        details.showIndentGuides = false
        details.highlightsCurrentLine = false
        details.rightMarginColumn = nil
        details.wrapsLines = true
        details.fontSize = 12
        details.lineHeight = 18
        details.backgroundCornerRadius = 0
        details.highlighter = { line, theme in [TextSpan(line, color: ChillPalette.of(theme).text)] }
        for w in [titleLabel, note] as [Widget] { w.isHitTestVisible = false }
        for w in [titleLabel, tree, note, details, create, checkOut, browse, refreshButton, collapseButton, divider, headerDivider] as [Widget] { addChild(w) }
        refreshButton.onPress = { [weak self] in self?.onRefresh() }
        collapseButton.onPress = { [weak self] in self?.onCollapse() }
        create.onPress = { [weak self] in self?.onCreate() }
        checkOut.onPress = { [weak self] in self.map { pane in pane.selected.map { pane.onCheckOut($0) } } }
        browse.onPress = { [weak self] in self.map { pane in pane.selected.map { pane.onBrowse($0) } } }
        tree.onSelect = { [weak self] id in self?.select(id) }
        tree.onActivate = { [weak self] id in
            guard let self else { return }
            guard let file = id.base as? FileID, let request = requests.first(where: { $0.number == file.number }),
                  let diff = files[file.number]?.first(where: { $0.path == file.path })?.diff else { return tree.toggleExpanded(id) }
            onOpenFile(request, file.path, diff)
        }
        tree.onExpansionChange = { [weak self] id, expanded in
            guard let self, expanded, let number = id.base as? Int, files[number] == nil,
                  let request = requests.first(where: { $0.number == number }) else { return }
            onLoadFiles(request)
        }
        update()
    }

    func startLoading() { if requests.isEmpty { message = L("Reading pull requests…"); update() } }

    func show(_ result: Result<[PullRequest], any Error>, branch: String) {
        self.branch = branch
        switch result {
        case .success(let list):
            // Another state may have other files.
            files = files.filter { number, _ in list.first { $0.number == number }.map { $0 == requests.first { $0.number == number } } == true }
            requests = list
            message = list.isEmpty ? L("No open pull requests") : ""
        case .failure(let error):
            requests = []
            message = error.localizedDescription
        }
        selected = requests.first { $0.number == selected?.number } ?? requests.first
        tree.selectedID = selected.map { AnyHashable($0.number) }
        update()
    }

    func show(files list: [(path: String, diff: String)], of number: Int) {
        files[number] = list
        update()
    }

    private func select(_ id: AnyHashable) {
        let number = id.base as? Int ?? (id.base as? FileID)?.number
        guard let request = requests.first(where: { $0.number == number }), request != selected else { return }
        selected = request
        update()
    }

    private func update() {
        let palette = ChillPalette.of(theme)
        tree.nodes = requests.map { request in
            var spans = [TextSpan("#\(request.number)  ", color: palette.textMuted), TextSpan(request.title, color: palette.text)]
            if request.branch == branch { spans.append(TextSpan("  " + L("checked out"), color: palette.accent)) }
            if request.isDraft { spans.append(TextSpan("  " + L("draft"), color: palette.textMuted)) }
            spans.append(TextSpan("  " + request.author, color: palette.textMuted))
            let (icon, color): (IconSymbol, SIMD4<Float>) = switch request.checks {
            case .passed: (.check, palette.success)
            case .failed: (.error, palette.danger)
            case .running: (.refresh, palette.warning)
            case .none: (.gitBranch, palette.textMuted)
            }
            let children = (files[request.number] ?? []).map {
                TreeViewWidget.Node(id: FileID(number: request.number, path: $0.path), title: $0.path, icon: .file)
            }
            return TreeViewWidget.Node(id: request.number, title: spans.map(\.text).joined(), icon: icon, iconColor: color, isExpandable: true,
                                       isExpandedByDefault: false, children: children, titleSpans: spans)
        }
        note.string = message
        var lines: [String] = []
        if let selected {
            lines = [selected.title, "\(selected.branch) → \(selected.base)"]
            switch selected.review {
            case "APPROVED": lines.append(L("Approved"))
            case "CHANGES_REQUESTED": lines.append(L("Changes requested"))
            case "REVIEW_REQUIRED": lines.append(L("Waits for a review"))
            default: break
            }
            if !selected.failed.isEmpty { lines.append(L("Failed checks: \(selected.failed.joined(separator: ", "))")) }
            if selected.checks == .running { lines.append(L("Checks are running")) }
            if !selected.body.isEmpty { lines += ["", selected.body] }
        }
        details.text = lines.joined(separator: "\n")
        checkOut.isEnabled = selected != nil && selected?.branch != branch
        browse.isEnabled = selected != nil
        setNeedsLayout()
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }
    override func environmentDidChange() { super.environmentDidChange(); update() }

    override func layoutSubviews() {
        let header: CGFloat = 40, width = bounds.width, column = floor(width * 0.55)
        let size = titleLabel.layoutSize(CGSize(width: 240, height: header))
        titleLabel.frame = CGRect(x: 12, y: 0, width: size.width, height: header)
        var x = titleLabel.frame.maxX + 16
        for button in [create, checkOut, browse] {
            let wanted = button.sizeThatFits(CGSize(width: 260, height: 28)).width
            button.frame = CGRect(x: x, y: 6, width: min(wanted, max(0, width - x - 76)), height: 28)
            x += wanted + 6
        }
        collapseButton.frame = CGRect(x: width - 32, y: 8, width: 24, height: 24)
        refreshButton.frame = CGRect(x: width - 60, y: 8, width: 24, height: 24)
        headerDivider.frame = CGRect(x: 0, y: header - 1, width: width, height: 1)
        let body = max(0, bounds.height - header), isEmpty = requests.isEmpty
        tree.frame = isEmpty ? .zero : CGRect(x: 6, y: header, width: max(0, column - 6), height: body)
        divider.frame = isEmpty ? .zero : CGRect(x: column, y: header, width: 1, height: body)
        details.frame = isEmpty ? .zero : CGRect(x: column + 1, y: header, width: max(0, width - column - 1), height: body)
        note.frame = isEmpty ? CGRect(x: 12, y: header + 8, width: max(0, width - 24), height: 60) : .zero
        for child in children { child.layout() }
    }
}
