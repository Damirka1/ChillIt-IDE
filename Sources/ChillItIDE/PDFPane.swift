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
            guard let document = PDFDocument(url: url) else { throw CocoaError(.fileReadCorruptFile) }
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                let box = page.bounds(for: .mediaBox)
                let thumbnail = page.thumbnail(of: NSSize(width: 1400, height: 1400 * box.height / max(1, box.width)), for: .mediaBox)
                if let tiff = thumbnail.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: temporary.appendingPathComponent(String(format: "%06d.png", index)))
                }
            }
            finish()
            #endif
        } catch { completed = true; status.string = L("Unable to open PDF: ") + error.localizedDescription }
    }
    deinit {
        if let process, process.isRunning { process.terminate(); process.waitUntilExit() }
        try? FileManager.default.removeItem(at: temporary)
    }
    /// Polled from the workspace update loop while system rendering runs off the UI thread.
    func update() -> Bool {
        guard !completed else { return false }
        if let process, !process.isRunning { finish() }
        return !completed
    }
    private func finish() {
        completed = true
        let files = ((try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            if let texture = images?.image(contentsOf: file) { pages.append(texture) }
        }
        if pages.count == 0 {
            status.string = L("Unable to open PDF. The file may be damaged or password protected.")
        } else { updateStatus() }
        setNeedsLayout()
    }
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
    for ($i = 0; $i -lt $pdf.PageCount; $i++) {
        $page = $pdf.GetPage($i)
        $stream = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
        try {
            $options = New-Object Windows.Data.Pdf.PdfPageRenderOptions
            $options.DestinationWidth = 1400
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

private final class PDFPages: Widget {
    var zoom: CGFloat = 1 { didSet { setNeedsLayout() } }
    private var images: [ImageWidget] = []
    var count: Int { images.count }
    func append(_ texture: any GfxTexture) { let image = ImageWidget(texture: texture); image.contentMode = .fit; images.append(image); addChild(image) }
    private var width: CGFloat { 800 * zoom }
    private func height(_ image: ImageWidget) -> CGFloat { guard let texture = image.texture else { return 0 }; return width * CGFloat(texture.height) / CGFloat(max(1, texture.width)) }
    func page(at offset: CGFloat) -> Int { var y: CGFloat = 16; for (index, image) in images.enumerated() { y += height(image) + 16; if offset < y { return index + 1 } }; return max(1, count) }
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { CGSize(width: width + 32, height: images.reduce(16) { $0 + height($1) + 16 }) }
    override func layoutSubviews() { var y: CGFloat = 16; for image in images { let h = height(image); image.frame = CGRect(x: max(16, (bounds.width - width) / 2), y: y, width: width, height: h); image.layout(); y += h + 16 } }
}
