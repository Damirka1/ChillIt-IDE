import ChillItCore
import AlloyApp
import Foundation
#if os(macOS)
import PDFKit
import AppKit
#endif

/// System PDF rasterization; the document is never decoded as editable text.
final class PDFPane: Widget {
    let url: URL
    private let scroll = ScrollViewWidget()
    private let pages = PDFPages()
    private let status: TextWidget
    private var zoomControl: ChoiceControl!
    private let images: UIImageStore?
    private var pendingScrollOffset: CGPoint?
    private var zoom: CGFloat = 1
    private var process: Process?
    private let canvas = RectangleWidget()
    #if os(macOS)
    private let job = PDFRenderJob()
    private var shownPages = 0
    #endif
    private let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("ChillItPDF-" + UUID().uuidString)
    private var completed = false

    init(renderer: TextRenderer, url: URL, images: UIImageStore?) {
        self.url = url
        self.images = images
        status = TextWidget(textRenderer: renderer)
        super.init()
        status.string = L("Loading PDF…")
        status.fontSize = 13
        zoomControl = ChoiceControl(renderer, options: ["50%", "75%", "100%", "150%", "200%"], selectedIndex: 2) { [weak self] index in
            guard let self else { return }
            let next: CGFloat = [0.5, 0.75, 1, 1.5, 2][index]
            let ratio = next / self.zoom
            self.pendingScrollOffset = CGPoint(x: self.scroll.contentOffset.x * ratio, y: self.scroll.contentOffset.y * ratio)
            self.zoom = next
            self.pages.zoom = self.zoom
            self.setNeedsLayout()
        }
        scroll.axes = .both
        scroll.setContent(pages)
        scroll.onContentOffsetChange = { [weak self] _ in self?.updateStatus() }
        canvas.isHitTestVisible = false
        addChild(canvas)
        addChild(scroll)
        addChild(status)
        addChild(zoomControl)
        do {
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            #if os(Windows)
            let script = temporary.appendingPathComponent("render.ps1")
            try Self.windowsScript.write(to: script, atomically: true, encoding: .utf8)
            let task = Process()
            task.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SystemRoot", default: "C:\\Windows"] + "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe")
            task.arguments = ["-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-ExecutionPolicy", "Bypass", "-File", script.path, url.path, temporary.path]
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try FileIOGate.start(task)
            process = task
            #elseif os(macOS)
            job.start(url: url, into: temporary)
            #else
            let tool = URL(fileURLWithPath: "/usr/bin/pdftoppm")
            guard FileManager.default.isExecutableFile(atPath: tool.path) else {
                completed = true
                status.string = L("Install poppler-utils to view PDF files.")
                return
            }
            let task = Process()
            task.executableURL = tool
            task.arguments = ["-cropbox", "-r", "150", "-png", url.path, temporary.appendingPathComponent("page").path]
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try FileIOGate.start(task)
            process = task
            #endif
        } catch { completed = true; status.string = L("Unable to open PDF: ") + error.localizedDescription }
    }
    deinit {
        #if os(macOS)
        job.cancel()
        #endif
        if let process, process.isRunning { process.terminate(); process.waitUntilExit() }
        try? FileManager.default.removeItem(at: temporary)
    }
    /// Polled from the workspace update loop while system rendering runs off the UI thread.
    func update() -> Bool {
        guard !completed else { return false }
        #if os(macOS)
        let progress = job.progress
        if pages.count == 0, !progress.sizes.isEmpty {
            pages.show(sizes: progress.sizes)
            updateStatus()
            setNeedsLayout()
        }
        while shownPages < progress.rendered {
            if let texture = images?.image(contentsOf: PDFRenderJob.file(shownPages, in: temporary)) { pages.setTexture(texture, at: shownPages) }
            shownPages += 1
        }
        if progress.finished {
            completed = true
            if pages.count == 0 { status.string = L("Unable to open PDF. The file may be damaged or password protected.") }
        }
        #else
        if let process, !process.isRunning { finish() }
        #endif
        return !completed
    }
    #if !os(macOS)
    private func finish() {
        completed = true
        let files = ((try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let textures = files.compactMap { images?.image(contentsOf: $0) }
        pages.show(sizes: textures.map { CGSize(width: $0.width, height: $0.height) })
        for (index, texture) in textures.enumerated() { pages.setTexture(texture, at: index) }
        if pages.count == 0 {
            status.string = L("Unable to open PDF. The file may be damaged or password protected.")
        } else { updateStatus() }
        setNeedsLayout()
    }
    #endif
    private func updateStatus() {
        guard pages.count > 0 else { return }
        let page = pages.page(at: scroll.contentOffset.y + scroll.bounds.height / 2)
        status.string = L("Page \(page) / \(pages.count) · \(Int(zoom * 100))%")
    }
    override func layoutSubviews() {
        status.color = theme.textPrimary
        status.frame = CGRect(x: 16, y: 6, width: max(0, bounds.width - 250), height: 26)
        status.layout()
        let controlSize = zoomControl.sizeThatFits(bounds.size)
        zoomControl.frame = CGRect(x: max(0, bounds.width - controlSize.width - 8), y: 3, width: controlSize.width, height: controlSize.height)
        zoomControl.layout()
        scroll.frame = CGRect(x: 0, y: 36, width: bounds.width, height: max(0, bounds.height - 36))
        let isDark = ChillPalette.of(theme).island == ChillPalette.dark.island
        // A desk darker than paper, so the sheets read as pages in both themes.
        canvas.color = isDark ? SIMD4(0.075, 0.078, 0.086, 1) : SIMD4(0.82, 0.83, 0.85, 1)
        canvas.frame = scroll.frame
        scroll.setNeedsLayout()
        scroll.layout()
        if let offset = pendingScrollOffset {
            pendingScrollOffset = nil
            scroll.contentOffset = offset
            scroll.layout()
        }
        updateStatus()
    }
    #if os(Windows)
    private static let windowsScript = #"""
param([string]$Source, [string]$Destination)
$ErrorActionPreference = 'Stop'
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    [Windows.Storage.StorageFile, Windows.Storage, ContentType=WindowsRuntime] | Out-Null
    [Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType=WindowsRuntime] | Out-Null
    [Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType=WindowsRuntime] | Out-Null
    $generic = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
    function AwaitResult($Operation, [Type]$Type) {
        $task = $generic.MakeGenericMethod($Type).Invoke($null, @($Operation))
        $task.GetAwaiter().GetResult()
    }
    $Source = [IO.Path]::GetFullPath($Source)
    $file = AwaitResult ([Windows.Storage.StorageFile]::GetFileFromPathAsync($Source)) ([Windows.Storage.StorageFile])
    $pdf = AwaitResult ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
    $widest = 1.0
    for ($i = 0; $i -lt $pdf.PageCount; $i++) {
        $page = $pdf.GetPage($i)
        $widest = [Math]::Max($widest, $page.Size.Width)
        $page.Dispose()
    }
    for ($i = 0; $i -lt $pdf.PageCount; $i++) {
        $page = $pdf.GetPage($i)
        $stream = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
        try {
            $options = New-Object Windows.Data.Pdf.PdfPageRenderOptions
            $options.DestinationWidth = [uint32][Math]::Max(1, 1400 * $page.Size.Width / $widest)
            $action = $page.RenderToStreamAsync($stream, $options)
            $actionMethod = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and !$_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' } | Select-Object -First 1
            $actionTask = $actionMethod.Invoke($null, @($action))
            $actionTask.GetAwaiter().GetResult()
            $reader = [System.IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($stream)
            $reader.Position = 0
            $output = [IO.File]::Create((Join-Path $Destination ('{0:D6}.png' -f $i)))
            try { $reader.CopyTo($output) } finally { $output.Dispose(); $reader.Dispose() }
        } finally { $stream.Dispose(); $page.Dispose() }
    }
} catch { [IO.File]::WriteAllText((Join-Path $Destination 'error.txt'), $_.Exception.Message) }
"""#
    #endif
}

/// The desk with paper sheets on it. Pages keep their relative sizes: the widest
/// one is 800 pt at 100%, and an A5 insert stays half of its A4 neighbours.
final class PDFPages: Widget {
    static let gap: CGFloat = 20
    static let margin: CGFloat = 28
    var zoom: CGFloat = 1 { didSet { setNeedsLayout() } }
    private(set) var sheets: [PDFSheet] = []
    private var sizes: [CGSize] = []
    private var widest: CGFloat = 1
    var count: Int { sheets.count }

    func show(sizes: [CGSize]) {
        removeAllChildren()
        self.sizes = sizes
        widest = max(1, sizes.map(\.width).max() ?? 1)
        sheets = sizes.map { _ in PDFSheet() }
        sheets.forEach(addChild)
        setNeedsLayout()
    }
    func setTexture(_ texture: any GfxTexture, at index: Int) {
        guard sheets.indices.contains(index) else { return }
        sheets[index].show(texture)
        setNeedsLayout()
    }
    private func size(_ index: Int) -> CGSize {
        let scale = 800 * zoom / widest
        return CGSize(width: (sizes[index].width * scale).rounded(), height: (sizes[index].height * scale).rounded())
    }
    func page(at offset: CGFloat) -> Int {
        var y = Self.margin
        for index in sheets.indices {
            y += size(index).height + Self.gap
            if offset < y { return index + 1 }
        }
        return max(1, count)
    }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize {
        let height = sheets.indices.reduce(Self.margin * 2 - Self.gap) { $0 + size($1).height + Self.gap }
        return CGSize(width: 800 * zoom + Self.margin * 2, height: height)
    }
    override func layoutSubviews() {
        var y = Self.margin
        for (index, sheet) in sheets.enumerated() {
            let size = size(index)
            sheet.frame = CGRect(x: max(Self.margin, ((bounds.width - size.width) / 2).rounded()), y: y, width: size.width, height: size.height)
            sheet.layout()
            y += size.height + Self.gap
        }
    }
    /// Long documents draw only the sheets on screen.
    override func renderChildren(into encoder: any GfxRenderCommandEncoder, context: inout WidgetRenderContext) {
        guard let parent else { return }
        let top = -frame.minY - 30, bottom = -frame.minY + parent.bounds.height + 30
        for sheet in sheets where sheet.frame.maxY > top && sheet.frame.minY < bottom {
            sheet.render(into: encoder, context: &context)
        }
    }
}

/// One sheet of paper: a shadow, an edge and the rendered page.
final class PDFSheet: Widget {
    private let shadow = ShadowWidget()
    private let edge = RectangleWidget()
    private let paper = RectangleWidget()
    private(set) var image: ImageWidget?

    override init() {
        super.init()
        shadow.cornerRadius = 2
        shadow.blurRadius = 14
        shadow.offsetY = 3
        paper.color = SIMD4(1, 1, 1, 1)
        [shadow, edge, paper].forEach { $0.isHitTestVisible = false; addChild($0) }
    }
    func show(_ texture: any GfxTexture) {
        image?.removeFromParent()
        let next = ImageWidget(texture: texture)
        next.contentMode = .fit
        image = next
        addChild(next)
        setNeedsLayout()
    }
    override func layoutSubviews() {
        let isDark = ChillPalette.of(theme).island == ChillPalette.dark.island
        shadow.color = SIMD4(0, 0, 0, isDark ? 0.55 : 0.28)
        edge.color = SIMD4(0, 0, 0, isDark ? 0.6 : 0.22)
        shadow.frame = bounds
        edge.frame = bounds.insetBy(dx: -1, dy: -1)
        paper.frame = bounds
        image?.frame = bounds
        children.forEach { $0.layout() }
    }
}

#if os(macOS)
/// Renders pages off the main thread; the pane polls `progress`.
final class PDFRenderJob: @unchecked Sendable {
    struct Progress { var sizes: [CGSize] = []; var rendered = 0; var finished = false }
    private let lock = NSLock()
    private var state = Progress()
    private var cancelled = false
    var progress: Progress { lock.withLock { state } }
    func cancel() { lock.withLock { cancelled = true } }
    static func file(_ index: Int, in folder: URL) -> URL { folder.appendingPathComponent(String(format: "%06d.png", index)) }

    func start(url: URL, into folder: URL) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { lock.withLock { state.finished = true } }
            guard let document = PDFDocument(url: url), !document.isLocked else { return }
            let sizes = (0..<document.pageCount).map { document.page(at: $0).map(Self.size) ?? CGSize(width: 612, height: 792) }
            lock.withLock { state.sizes = sizes }
            let scale = 1600 / max(1, sizes.map(\.width).max() ?? 1)
            for index in sizes.indices {
                if lock.withLock({ cancelled }) { return }
                autoreleasepool {
                    if let page = document.page(at: index) { Self.render(page, size: sizes[index], scale: scale, to: Self.file(index, in: folder)) }
                }
                lock.withLock { state.rendered = index + 1 }
            }
        }
    }
    /// The visible page: cropped like in a viewer and turned as the document says.
    private static func size(_ page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox).size
        return page.rotation % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
    }
    private static func render(_ page: PDFPage, size: CGSize, scale: CGFloat, to file: URL) {
        let width = max(1, Int(size.width * scale)), height = min(8192, max(1, Int(size.height * scale)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        page.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
    }
}
#endif
