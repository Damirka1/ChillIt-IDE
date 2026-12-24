import AlloyApp
import ChillItCore
import Foundation

/// The answer to a request of an `.http` file.
final class HTTPPane: Widget {
    var onCollapse: () -> Void = {}
    var onStop: () -> Void = {}
    var onEnvironments: (CGPoint) -> Void = { _ in }
    var environmentName: String? { didSet { environmentButton.title = environmentName ?? L("No environment"); setNeedsLayout() } }
    private(set) var response: HTTPResponse?
    private(set) var isSending = false
    private var failure: String?
    private let titleLabel: Label
    private var title = L("HTTP Client")
    private let statusLabel: Label
    private let bodyToggle: TextToggle
    private let headersToggle: TextToggle
    private let environmentButton: TextButton
    private let stopButton: IconButton
    private let collapseButton: IconButton
    let content: CodeEditorWidget
    private var showsHeaders = false

    init(renderer: TextRenderer) {
        titleLabel = Label(renderer, L("HTTP Client"), size: 13)
        statusLabel = Label(renderer, L("Press ▶ next to a request in an .http file"), size: 12, role: .muted)
        bodyToggle = TextToggle(renderer, L("Body"), accessibility: L("Body"), isOn: true) { _ in }
        headersToggle = TextToggle(renderer, L("Headers"), accessibility: L("Headers")) { _ in }
        environmentButton = TextButton(renderer, L("No environment")) {}
        stopButton = IconButton(.stop, side: 24, iconSize: 14, accessibility: L("Stop the request")) {}
        collapseButton = IconButton(.minus, side: 24, iconSize: 14, accessibility: L("Hide HTTP Client")) {}
        content = CodeEditorWidget(textRenderer: renderer, text: "")
        super.init()
        clipsToBounds = true
        content.isEditable = false
        content.wrapsLines = true
        content.showIndentGuides = false
        content.rightMarginColumn = nil
        content.fontSize = 12
        content.lineHeight = 18
        content.backgroundCornerRadius = 0
        for w in [titleLabel, statusLabel] as [Widget] { w.isHitTestVisible = false }
        for w in [titleLabel, statusLabel, bodyToggle, headersToggle, environmentButton, stopButton, collapseButton, content] as [Widget] { addChild(w) }
        bodyToggle.onChange = { [weak self] _ in self?.showsHeaders = false; self?.update() }
        headersToggle.onChange = { [weak self] _ in self?.showsHeaders = true; self?.update() }
        environmentButton.onPress = { [weak self] in
            guard let self else { return }
            let frame = environmentButton.absoluteFrame
            onEnvironments(CGPoint(x: frame.minX, y: frame.maxY + 4))
        }
        stopButton.onPress = { [weak self] in self?.onStop() }
        collapseButton.onPress = { [weak self] in self?.onCollapse() }
        update()
    }

    func begin(_ title: String) {
        self.title = title
        isSending = true
        response = nil
        failure = nil
        update()
    }

    func finish(_ result: Result<HTTPResponse, any Error>) {
        isSending = false
        switch result {
        case .success(let value): response = value
        case .failure(let error): failure = error is CancellationError ? L("Stopped") : error.localizedDescription
        }
        update()
    }

    private func update() {
        bodyToggle.setOn(!showsHeaders)
        headersToggle.setOn(showsHeaders)
        stopButton.isEnabled = isSending
        var text = ""
        if isSending {
            statusLabel.string = L("Waiting for the answer…")
            statusLabel.role = .muted
        } else if let failure {
            // The reason may be long, so it stands below.
            statusLabel.string = L("No answer")
            text = failure
            statusLabel.role = .danger
        } else if let response {
            let size = response.body.count < 1024 ? "\(response.body.count) B" : String(format: "%.1f KB", Double(response.body.count) / 1024)
            statusLabel.string = "\(response.status) \(Self.name(response.status)) · \(Int(response.seconds * 1000)) ms · \(size)" + (response.isCut ? L(" (the beginning)") : "")
            statusLabel.role = response.status < 300 ? .accent : response.status < 400 ? .warning : .danger
            text = showsHeaders ? response.headers.map { "\($0.name): \($0.value)" }.joined(separator: "\n") : response.text
        }
        content.showsLineNumbers = failure == nil
        content.gutterWidth = failure == nil ? 46 : 4
        content.highlighter = failure != nil ? ChillHighlighter.make(for: .plainText) : showsHeaders ? HTTPHighlighter.make() : ChillHighlighter.make(for: response?.isJSON == true ? .json : response?.type.contains("html") == true ? .html : .plainText)
        if content.text != text { content.text = text }
        setNeedsLayout()
    }

    private static func name(_ status: Int) -> String {
        [200: "OK", 201: "Created", 202: "Accepted", 204: "No Content", 301: "Moved Permanently", 302: "Found", 304: "Not Modified", 400: "Bad Request",
         401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict", 415: "Unsupported Media Type",
         422: "Unprocessable Content", 429: "Too Many Requests", 500: "Internal Server Error", 502: "Bad Gateway", 503: "Service Unavailable", 504: "Gateway Timeout"][status] ?? ""
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize { proposed }
    override func environmentDidChange() { super.environmentDidChange(); update() }

    override func layoutSubviews() {
        let header: CGFloat = 36, width = bounds.width
        collapseButton.frame = CGRect(x: width - 32, y: 6, width: 24, height: 24)
        stopButton.frame = CGRect(x: width - 60, y: 6, width: 24, height: 24)
        var x = width - 68
        for item in [environmentButton, headersToggle, bodyToggle] as [Widget] {
            let wanted = item.sizeThatFits(CGSize(width: 200, height: 24)).width
            x -= wanted
            item.frame = CGRect(x: x, y: 6, width: wanted, height: 24)
            x -= 4
        }
        // The name of the request gives way to the status.
        let statusWidth = ceil(statusLabel.width(of: statusLabel.string)) + 2
        titleLabel.setString(title, truncatingTo: max(60, x - 12 - 14 - statusWidth - 6))
        titleLabel.frame = CGRect(x: 12, y: 0, width: ceil(titleLabel.width(of: titleLabel.string)) + 1, height: header)
        statusLabel.frame = CGRect(x: titleLabel.frame.maxX + 14, y: 0, width: max(0, x - titleLabel.frame.maxX - 20), height: header)
        content.frame = content.text.isEmpty ? .zero : CGRect(x: 6, y: header, width: max(0, width - 12), height: max(0, bounds.height - header - 4))
        for child in children { child.layout() }
    }
}

/// Colors of `.http` files.
enum HTTPHighlighter {
    static func make() -> SyntaxHighlighter {
        let json = ChillHighlighter.make(for: .json)
        return { line, theme in
            let palette = ChillPalette.of(theme), text = palette.text
            func role(_ role: SyntaxRole) -> SIMD4<Float> { palette.syntax[role] ?? text }
            if line.hasPrefix("#") || line.hasPrefix("//") { return [TextSpan(line, color: role(.comment))] }
            if let space = line.firstIndex(of: " "), ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "TRACE"].contains(line[..<space]) {
                return [TextSpan(String(line[..<space]), color: role(.keyword)), TextSpan(String(line[space...]), color: role(.string))]
            }
            if line.hasPrefix("@"), let equals = line.firstIndex(of: "=") {
                return [TextSpan(String(line[..<equals]), color: role(.keyword)), TextSpan(String(line[equals...]), color: text)]
            }
            if let colon = line.firstIndex(of: ":"), colon != line.startIndex, line[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
                return [TextSpan(String(line[..<colon]), color: role(.keyword)), TextSpan(String(line[colon...]), color: text)]
            }
            return json(line, theme)
        }
    }
}
