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
        // Every vector icon in the UI library (tab close buttons, the debugger's arrow, find fields…)
        // draws the app's crisp glyph instead, where one means the same thing.
        IconTextureCache.shared.symbolTexture = { [weak self] symbol in
            Self.crispGlyphName(for: symbol).flatMap { self?.uiGlyph($0) }
        }
    }

    /// Glyphs that show exactly what the symbol means; the others keep the vector icon.
    static func crispGlyphName(for symbol: IconSymbol) -> String? {
        switch symbol {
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
        case .bookmark: "bookmark"
        case .sun: "sun"
        case .moon: "moon"
        case .arrowUp: "arrow-up"
        case .arrowDown: "arrow-down"
        default: nil
        }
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

    /// Tree look shared by the panes: the app's thin chevrons and 18 pt icons.
    func style(_ tree: TreeViewWidget) {
        tree.iconSize = 18
        if let collapsed = uiGlyph("chevron-right"), let expanded = uiGlyph("chevron-down") {
            tree.disclosureTextures = (collapsed, expanded)
        }
    }

    func appIcon(pixelSize: Int = 64) -> (any GfxTexture)? {
        texture(relativePath: "AppIcon/png/\(pixelSize).png")
    }

    /// Monochrome template glyph from `Assets/Icons/png/` (use with `ImageWidget.RenderMode.template`).
    func uiGlyph(_ name: String) -> (any GfxTexture)? {
        texture(relativePath: "Icons/png/\(name)\(scaleSuffix).png")
            ?? texture(relativePath: "Icons/png/\(name).png")
    }

    /// Crisp 10×10 (1 px stroke) Windows 11 close glyph matching the 10×10 maximize square.
    func nativeWindowCloseGlyph() -> (any GfxTexture)? {
        guard let store else { return nil }
        let s = max(1, Int((10 * scale).rounded()))
        let key = "procedural:win-close-\(s)"
        if let cached = cache[key] { return cached }
        // Build an uncompressed 32-bit top-down TGA with a 1 px crisp diagonal X.
        var tga = Data(count: 18 + s * s * 4)
        tga[2] = 2 // uncompressed true-color
        tga[12] = UInt8(s & 0xFF); tga[13] = UInt8((s >> 8) & 0xFF)
        tga[14] = UInt8(s & 0xFF); tga[15] = UInt8((s >> 8) & 0xFF)
        tga[16] = 32 // 32 bpp BGRA
        tga[17] = 0x28 // top-left origin + 8 alpha bits
        let halfStroke = 0.5 * Double(scale)
        let pad = 0.5 * Double(scale)
        let lo = pad, hi = Double(s) - pad
        let diagLen = max(1.0, (hi - lo) * sqrt(2.0))
        for y in 0..<s {
            for x in 0..<s {
                let px = Double(x) + 0.5
                let py = Double(y) + 0.5
                // Distance to diagonal 1: (lo, lo) -> (hi, hi)
                let d1 = abs((px - lo) - (py - lo)) / sqrt(2.0)
                let t1 = ((px - lo) + (py - lo)) / (sqrt(2.0) * diagLen)
                let dist1 = (t1 >= 0 && t1 <= 1) ? d1 : min(hypot(px - lo, py - lo), hypot(px - hi, py - hi))
                // Distance to diagonal 2: (hi, lo) -> (lo, hi)
                let d2 = abs((hi - px) - (py - lo)) / sqrt(2.0)
                let t2 = ((hi - px) + (py - lo)) / (sqrt(2.0) * diagLen)
                let dist2 = (t2 >= 0 && t2 <= 1) ? d2 : min(hypot(px - hi, py - lo), hypot(px - lo, py - hi))
                let dist = min(dist1, dist2)
                let cov = max(0.0, min(1.0, halfStroke + 0.5 - dist))
                let a = UInt8((cov * 255.0).rounded())
                let idx = 18 + (y * s + x) * 4
                tga[idx + 0] = 255
                tga[idx + 1] = 255
                tga[idx + 2] = 255
                tga[idx + 3] = a
            }
        }
        let tex = store.image(data: tga, key: key)
        if let tex { cache[key] = tex }
        return tex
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
        case .bookmark: "bookmark"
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

    /// Looks for an icon the app draws, not for `manifest.json`: the macOS app bundle ships the
    /// pictures without it, and a project's own `Assets` folder has no such icon.
    static func isAssetsRoot(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("Icons/png/tool-logcat.png").path)
    }

    private static func locateAssetsRoot() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.chillItResources.resourceURL {
            candidates.append(res.appendingPathComponent("Assets"))
        }
        // The macOS app bundle keeps them in Contents/Resources/Assets.
        if let res = Bundle.main.resourceURL {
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
            if isAssetsRoot(url) {
                return url
            }
        }
        return nil
    }
}

/// Renders a crisp raster icon from `Assets/` (template glyph, themed status, or file icon)
/// with automatic fallback to `IconWidget` when assets are unavailable.
class AssetIcon: Widget {
    var rotation: Float {
        get { image.rotation }
        set {
            image.rotation = newValue
            fallback?.rotation = newValue
        }
    }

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

    /// The app's glyph for a symbol, drawn crisply from the assets (the vector icon only as a fallback).
    convenience init(_ symbol: IconSymbol, size: CGFloat = 16) {
        self.init(.glyph(ChillIcons.glyphName(for: symbol)), size: size, fallbackSymbol: symbol)
    }

    /// Shows another symbol's glyph.
    func setSymbol(_ symbol: IconSymbol) {
        source = .glyph(ChillIcons.glyphName(for: symbol))
        fallback?.symbol = symbol
    }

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

/// Follows the dropdown lifetime, including dismissal by Escape or an outside click.
final class MenuChevron: AssetIcon {
    private var turn = WidgetAnimation(current: 0, target: 0)

    init() {
        super.init(.glyph("chevron-down"), size: 16, fallbackSymbol: .chevronDown)
    }

    func setOpen(_ open: Bool) {
        turn.animate(to: open ? 1 : 0, stiffness: 320, damping: 30)
        requestAnimationTick()
    }

    override func updateAnimation(dt: Float) {
        super.updateAnimation(dt: dt)
        guard !turn.isSettled else { return }
        turn.tick(dt: dt)
        rotation = .pi * min(1, max(0, turn.current))
        if !turn.isSettled { requestAnimationTick() }
    }
}
