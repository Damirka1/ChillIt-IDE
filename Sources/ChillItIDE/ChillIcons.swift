import AlloyApp
import Foundation

/// Loads and caches raster icons from `Assets/` (app icon, 89 UI template glyphs,
/// 17 themed status icons, 27 file-type icons, and 8 folder icons) via `UIImageStore`.
final class ChillIcons {
    nonisolated(unsafe) static let shared = ChillIcons()

    private var store: UIImageStore?
    private var cache: [String: any GfxTexture] = [:]
    private var scale: CGFloat = 1
    private var fileRules: [(fileNames: Set<String>, extensions: [String], iconName: String)] = []

    let assetsRoot: URL?

    private init() {
        self.assetsRoot = Self.locateAssetsRoot()
        loadMapping()
    }

    func configure(store: UIImageStore?, scale: CGFloat) {
        self.store = store
        self.scale = max(scale, 1)
    }

    var windowsIconPath: String? {
        guard let root = assetsRoot else { return nil }
        let url = root.appendingPathComponent("AppIcon/windows/ChillIt.ico")
        return FileManager.default.fileExists(atPath: url.path) ? url.path : nil
    }

    private var scaleSuffix: String {
        if scale >= 1.75 { return "@2x" }
        if scale >= 1.25 { return "@1.5x" }
        return ""
    }

    private func texture(relativePath: String) -> (any GfxTexture)? {
        if let cached = cache[relativePath] { return cached }
        guard let root = assetsRoot, let store else { return nil }
        let url = root.appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: url),
              let tex = store.image(data: data, key: relativePath) else { return nil }
        cache[relativePath] = tex
        return tex
    }

    func appIcon(pixelSize: Int = 64) -> (any GfxTexture)? {
        texture(relativePath: "AppIcon/png/\(pixelSize).png")
    }

    /// Monochrome template glyph from `Assets/Icons/png/` (use with `ImageWidget.RenderMode.template`).
    func uiGlyph(_ name: String) -> (any GfxTexture)? {
        texture(relativePath: "Icons/png/\(name)\(scaleSuffix).png")
            ?? texture(relativePath: "Icons/png/\(name).png")
    }

    /// Pre-colored status icon from `Assets/Icons/status/<light|dark>/` (use with `.original`).
    func statusIcon(_ name: String, dark: Bool) -> (any GfxTexture)? {
        let mode = dark ? "dark" : "light"
        return texture(relativePath: "Icons/status/\(mode)/\(name)\(scaleSuffix).png")
            ?? texture(relativePath: "Icons/status/\(mode)/\(name).png")
    }

    /// Colored file-type icon from `Assets/FileIcons/png/<light|dark>/` matched by `mapping.json`.
    func fileIcon(forFileName fileName: String, dark: Bool) -> (any GfxTexture)? {
        let iconName = fileIconName(for: fileName)
        let mode = dark ? "dark" : "light"
        return texture(relativePath: "FileIcons/png/\(mode)/\(iconName)\(scaleSuffix).png")
            ?? texture(relativePath: "FileIcons/png/\(mode)/\(iconName).png")
    }

    /// Colored folder icon from `Assets/FileIcons/png/<light|dark>/`.
    func folderIcon(forFolderName name: String, isOpen: Bool, dark: Bool) -> (any GfxTexture)? {
        let iconName = folderIconName(for: name, isOpen: isOpen)
        let mode = dark ? "dark" : "light"
        return texture(relativePath: "FileIcons/png/\(mode)/\(iconName)\(scaleSuffix).png")
            ?? texture(relativePath: "FileIcons/png/\(mode)/\(iconName).png")
    }

    /// Maps an `IconSymbol` to the corresponding template glyph name in `Assets/Icons/png/`.
    static func glyphName(for symbol: IconSymbol) -> String {
        switch symbol {
        case .folder: "tool-project"
        case .folderOpen: "tool-project"
        case .file: "new-file"
        case .code: "tool-structure"
        case .search: "search"
        case .settings: "settings"
        case .play: "run"
        case .stop: "stop"
        case .plus: "plus"
        case .minus: "minus"
        case .close: "close"
        case .check: "check"
        case .chevronRight: "chevron-right"
        case .chevronDown: "chevron-down"
        case .gitBranch: "branch"
        case .terminal: "tool-terminal"
        case .bug: "debug"
        case .warning: "warning"
        case .error: "error"
        case .info: "info"
        case .refresh: "refresh"
        case .sidebar: "sidebar"
        case .splitHorizontal: "split-horizontal"
        case .splitVertical: "split-vertical"
        case .pencil: "edit"
        case .trash: "trash"
        case .photo: "new-file"
        case .sun: "sun"
        case .moon: "moon"
        case .arrowUp: "arrow-up-folder"
        case .arrowDown: "arrow-down"
        }
    }

    func fileIconName(for fileName: String) -> String {
        let lower = fileName.lowercased()
        // 1. Exact file name match (e.g. Package.swift, CMakeLists.txt, .gitignore)
        for rule in fileRules where rule.fileNames.contains(lower) {
            return rule.iconName
        }
        // 2. Longest matching extension (e.g. .gradle.kts before .kts)
        var bestIcon: String?
        var bestLen = 0
        for rule in fileRules {
            for ext in rule.extensions where lower.hasSuffix(ext) && ext.count > bestLen {
                bestLen = ext.count
                bestIcon = rule.iconName
            }
        }
        return bestIcon ?? "text"
    }

    func folderIconName(for name: String, isOpen: Bool) -> String {
        switch name.lowercased() {
        case "sources", "src", "source": return "folder-source"
        case "tests", "test", "spec", "specs": return "folder-test"
        case "resources", "assets", "res": return "folder-resources"
        case ".build", "build", "out", "deriveddata": return "folder-build"
        case ".git": return "folder-git"
        default: return isOpen ? "folder-open" : "folder"
        }
    }

    private func loadMapping() {
        guard let root = assetsRoot else { return }
        let url = root.appendingPathComponent("FileIcons/mapping.json")
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
            return
        }
        var parsed: [(fileNames: Set<String>, extensions: [String], iconName: String)] = []
        for (iconName, entry) in raw {
            guard (entry["kind"] as? String) == "file" else { continue }
            let exts = (entry["extensions"] as? [String] ?? []).map { $0.lowercased() }
            let names = Set((entry["fileNames"] as? [String] ?? []).map { $0.lowercased() })
            parsed.append((fileNames: names, extensions: exts, iconName: iconName))
        }
        fileRules = parsed
    }

    private static func locateAssetsRoot() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.module.resourceURL {
            candidates.append(res.appendingPathComponent("Assets"))
        }
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Assets"))
        if let exe = Bundle.main.executableURL {
            var dir = exe.deletingLastPathComponent()
            for _ in 0..<6 {
                candidates.append(dir.appendingPathComponent("Assets"))
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }
        for url in candidates {
            if fm.fileExists(atPath: url.appendingPathComponent("manifest.json").path) {
                return url
            }
        }
        return nil
    }
}

/// Renders a crisp raster icon from `Assets/` (template glyph, themed status, or file icon)
/// with automatic fallback to `IconWidget` when assets are unavailable.
final class AssetIcon: Widget {
    enum Source {
        case glyph(String)
        case status(String)
        case file(String)
        case appIcon(Int)
    }

    var source: Source {
        didSet { setNeedsLayout() }
    }
    var color: SIMD4<Float> = .one {
        didSet {
            image.tintColor = color
            fallback?.color = color
        }
    }
    var iconSize: CGFloat {
        didSet { setNeedsLayout() }
    }

    private let image = ImageWidget()
    private let fallback: IconWidget?

    init(_ source: Source, size: CGFloat = 16, fallbackSymbol: IconSymbol? = nil) {
        self.source = source
        self.iconSize = size
        self.fallback = fallbackSymbol.map { IconWidget($0, size: size) }
        super.init()
        isHitTestVisible = false
        image.contentMode = .fit
        image.isHitTestVisible = false
        addChild(image)
        if let fallback {
            fallback.isHitTestVisible = false
            addChild(fallback)
        }
    }

    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        CGSize(width: iconSize, height: iconSize)
    }

    override func environmentDidChange() {
        super.environmentDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let isDark = ChillPalette.of(theme).island == ChillPalette.dark.island
        let tex: (any GfxTexture)?
        switch source {
        case .glyph(let name):
            tex = ChillIcons.shared.uiGlyph(name)
            image.renderMode = .template
            image.tintColor = color
        case .status(let name):
            tex = ChillIcons.shared.statusIcon(name, dark: isDark)
            image.renderMode = .original
            image.tintColor = .one
        case .file(let name):
            tex = ChillIcons.shared.fileIcon(forFileName: name, dark: isDark)
            image.renderMode = .original
            image.tintColor = .one
        case .appIcon(let px):
            tex = ChillIcons.shared.appIcon(pixelSize: px)
            image.renderMode = .original
            image.tintColor = .one
        }
        image.texture = tex
        if tex != nil {
            image.frame = bounds
            image.layout()
            fallback?.frame = .zero
        } else {
            image.frame = .zero
            if let fallback {
                fallback.color = color
                fallback.frame = bounds
                fallback.layout()
            }
        }
    }
}
