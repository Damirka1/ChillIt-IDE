import AlloyApp
import ChillItCore
import Foundation
import Testing
@testable import ChillItIDE

/// The whole window with an Android project. The live part runs CHILLIT_ANDROID_PROJECT on an
/// emulator and, with CHILLIT_ANDROID_SHOTS, leaves pictures of the window in that folder.
@MainActor
@Suite(.serialized)
struct AndroidWindowTests {
    private func project() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-android-" + UUID().uuidString)
        let app = folder.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try "include(\":app\")\n".write(to: folder.appendingPathComponent("settings.gradle.kts"), atomically: true, encoding: .utf8)
        try "plugins { id(\"com.android.application\") }\n".write(to: app.appendingPathComponent("build.gradle.kts"), atomically: true, encoding: .utf8)
        return folder
    }

    @Test(.timeLimit(.minutes(5))) func androidProjectShowsTheDevicePicker() throws {
        guard let harness = try WindowHarness() else { return }   // no Metal device
        let window = harness.window
        defer { window.shutdown() }
        let folder = try project()
        defer { try? FileManager.default.removeItem(at: folder) }
        let before = window.runToolbarGroup.device == nil
        #expect(before)
        window.open(path: folder.path)
        let found = harness.run(until: { window.runToolbarGroup.targetName == "app (Android)" })
        #expect(found)
        let listed = harness.run(until: { !(window.runToolbarGroup.device?.name ?? "…").hasSuffix("…") }, limit: 30)
        #expect(listed)
        let sleeps = harness.sleeps()
        #expect(sleeps)
    }

    @Test(.timeLimit(.minutes(5))) func screenMovesToItsOwnWindowAndBack() throws {
        guard let harness = try WindowHarness() else { return }
        let window = harness.window
        defer { window.shutdown() }
        let pane = window.rightPanel.androidPane
        window.showRightTool(.android)
        harness.step()
        let docked = pane.screenPanel.parent === pane && pane.screenPanel.windowButton.frame.width > 0
        #expect(docked)
        pane.screenPanel.windowButton.onPress()
        harness.step()
        harness.stepSecond()
        let second = try #require(harness.second)
        let moved = pane.isDetached && pane.screenPanel.parent === second.context.root && pane.screenPanel.frame.size == second.context.viewportSize
        #expect(moved)
        // The keyboard goes to the window the screen is in.
        let handler = pane.screenView.resolvedInputHandler === second.context.inputHandler
        #expect(handler)
        pane.show(.files)
        pane.show(.screen)
        harness.step()
        let stays = pane.screenPanel.parent === second.context.root
        #expect(stays)
        second.context.closeWindow()
        harness.step()
        let back = !pane.isDetached && pane.screenPanel.parent === pane && pane.screenView.resolvedInputHandler === harness.context.inputHandler
        #expect(back)
        pane.detach()
        window.shutdown()
        let closed = harness.second == nil && !pane.isDetached
        #expect(closed)
    }

    @Test func logcatFollowsUntilSomethingIsRead() throws {
        guard let harness = try WindowHarness() else { return }
        defer { harness.window.shutdown() }
        let list = LogcatList(renderer: try #require(harness.context.textRenderer))
        harness.context.root = list
        func lines(_ range: Range<Int>) -> [AndroidLogLine] {
            range.compactMap { AndroidLogLine(Array("12-16 01:17:36.905 10207 1 1 I Tag: line \($0)".utf8)) }
        }
        list.replace(with: lines(0..<500))
        harness.step()
        list.append(lines(500..<600))
        harness.step()
        #expect(list.isFollowing)
        func point(_ y: CGFloat) -> PointerEvent { PointerEvent(position: CGPoint(x: 300, y: y)) }
        // The last line is at the bottom.
        _ = list.pointerDown(point(list.bounds.height - 4))
        _ = list.pointerUp(point(list.bounds.height - 4))
        #expect(list.selectedLines.map(\.message) == ["line 599"])
        #expect(!list.isFollowing)
        list.append(lines(600..<700))
        #expect(list.selectedLines.map(\.message) == ["line 599"])
        _ = list.pointerDown(PointerEvent(position: CGPoint(x: 300, y: list.bounds.height - 4 - 2 * LogcatList.rowHeight), modifiers: .shift))
        #expect(list.selectedLines.count == 3)
        list.scrollToEnd()
        #expect(list.isFollowing)
        _ = list.scroll(by: CGPoint(x: 0, y: -100))
        #expect(!list.isFollowing)
        _ = list.scroll(by: CGPoint(x: 0, y: 200))
        #expect(list.isFollowing)
    }

    /// Debugs CHILLIT_ANDROID_DEBUG from the toolbar, stopping at the line with CHILLIT_ANDROID_STOP.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHILLIT_ANDROID_DEBUG"] != nil), .timeLimit(.minutes(10)))
    func debugsFromTheToolbar() throws {
        let env = ProcessInfo.processInfo.environment
        guard let harness = try WindowHarness(size: CGSize(width: 1400, height: 860)) else { return }
        let window = harness.window
        defer { window.shutdown() }
        let root = URL(fileURLWithPath: try #require(env["CHILLIT_ANDROID_DEBUG"])), wanted = try #require(env["CHILLIT_ANDROID_STOP"])
        window.open(path: root.path)
        let ready = harness.run(until: { !(window.runToolbarGroup.device?.name ?? "…").hasSuffix("…") }, limit: 30)
        #expect(ready)
        let files = FileManager.default.enumerator(at: root.appendingPathComponent("app/src"), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let source = try #require(files.first { $0.lastPathComponent.hasPrefix("MainActivity") })
        window.open(path: source.path)
        let line = try #require(String(contentsOf: source, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).firstIndex { $0.contains(wanted) })
        _ = harness.run(until: { window.displayedDocumentURL == source }, limit: 10)
        window.toggleBreakpoint(url: source, line: line, askCondition: false)
        window.startDebugging()
        let paused = harness.run(until: { window.debugPane.isPaused || !window.debugPane.isActive }, limit: 300)
        _ = harness.run(until: { false }, limit: 3)
        let isPaused = window.debugPane.isPaused
        #expect(paused && isPaused)
        if let folder = env["CHILLIT_ANDROID_SHOTS"], let image = ChillItIDE.visualCapture(harness.context, scaleOverride: 1) {
            ChillItIDE.writeBMP(width: image.width, height: image.height, bgra: image.bytes, to: folder + "/8-debug.bmp")
        }
        window.debugPane.onStepOver()
        _ = harness.run(until: { false }, limit: 2)
        let pausedAgain = window.debugPane.isPaused
        #expect(pausedAgain)
        window.debugPane.onResume()
        let picture = harness.run(until: { window.rightPanel.androidPane.screenView.hasPicture }, limit: 30)
        #expect(picture)
        let running = window.debugPane.isActive && !window.debugPane.isPaused
        #expect(running)
        window.debugPane.onStop()
        let ended = harness.run(until: { !window.debugPane.isActive }, limit: 10)
        #expect(ended)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHILLIT_ANDROID_PROJECT"] != nil), .timeLimit(.minutes(10)))
    func runsFromTheToolbar() throws {
        let env = ProcessInfo.processInfo.environment
        guard let harness = try WindowHarness(size: CGSize(width: 1400, height: 860)) else { return }
        let window = harness.window
        defer { window.shutdown() }
        func shot(_ name: String) {
            guard let folder = env["CHILLIT_ANDROID_SHOTS"] else { return }
            for _ in 0..<30 { harness.step() }
            if let image = ChillItIDE.visualCapture(harness.context, scaleOverride: 1) {
                ChillItIDE.writeBMP(width: image.width, height: image.height, bgra: image.bytes, to: folder + "/\(name).bmp")
            }
        }
        window.open(path: try #require(env["CHILLIT_ANDROID_PROJECT"]))
        let ready = harness.run(until: { !(window.runToolbarGroup.device?.name ?? "…").hasSuffix("…") }, limit: 30)
        #expect(ready)
        window.toggleDeviceMenu()
        _ = harness.run(until: { false }, limit: 2)
        shot("1-devices")
        window.dismissDropdown()

        window.runSelected()
        let expected = env["CHILLIT_ANDROID_EXPECT"] ?? "Starting "
        func console() -> String {
            let screen = window.runPane.terminal.screenForOutput
            return (screen.scrollback + screen.lines).map { String($0.map(\.character)) }.joined(separator: "\n")
        }
        let launched = harness.run(until: { console().contains(expected) || !window.runPane.isRunning }, limit: 500)
        let shown = harness.run(until: { window.rightPanel.androidPane.screenView.hasPicture }, limit: 60)
        #expect(shown)
        _ = harness.run(until: { false }, limit: 1)
        shot("2-running")
        let text = console()
        #expect(launched && text.contains(expected), "\(text.suffix(800))")
        let device = window.runToolbarGroup.device?.isRunning == true
        #expect(device)
        // Logcat starts with the project's app only.
        window.showBottomTool(.logcat)
        let logcat = window.logcatPane
        let logged = harness.run(until: { !logcat.lines.isEmpty }, limit: 20)
        #expect(logged)
        let users = Set(logcat.lines.map(\.uid))
        #expect(users.count == 1 && (users.first ?? 0) >= 10_000, "\(users)")
        let app = logcat.filter.package
        #expect(app == logcat.projectApp && app != nil)
        shot("2a-logcat-app")
        let own = logcat.lines.count
        logcat.show(.everything)
        let more = harness.run(until: { logcat.lines.count > own + 100 }, limit: 20)
        #expect(more)
        shot("2b-logcat-all")
        logcat.search.text = "er"
        logcat.show(.everything, level: .info)
        _ = harness.run(until: { false }, limit: 1)
        let matching = logcat.lines.allSatisfy { ($0.message + $0.tag).lowercased().contains("er") && $0.level >= .info } && !logcat.lines.isEmpty
        #expect(matching)
        shot("2c-logcat-search")
        logcat.search.text = ""
        logcat.show(.project, level: .verbose)

        let pane = window.rightPanel.androidPane
        pane.detach()
        _ = harness.run(until: { harness.stepSecond(); return false }, limit: 1)
        let picture = harness.second != nil && pane.screenView.hasPicture
        #expect(picture)
        shot("2d-detached")
        if let folder = env["CHILLIT_ANDROID_SHOTS"], let second = harness.second, let image = ChillItIDE.visualCapture(second.context, scaleOverride: 1) {
            ChillItIDE.writeBMP(width: image.width, height: image.height, bgra: image.bytes, to: folder + "/2e-window.bmp")
        }
        pane.attach()
        harness.step()
        let kept = pane.screenView.hasPicture
        #expect(kept)

        window.stopRun()
        let stopped = !window.runPane.isRunning && !window.runToolbarGroup.isRunning
        #expect(stopped)
        shot("3-stopped")
    }

    /// The panel with the device's screen and files: CHILLIT_ANDROID_DEVICE is an `AndroidDevice.id`
    /// that is switched on.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHILLIT_ANDROID_DEVICE"] != nil), .timeLimit(.minutes(5)))
    func showsTheScreenAndFiles() throws {
        let env = ProcessInfo.processInfo.environment
        guard let harness = try WindowHarness(size: CGSize(width: 1400, height: 860)) else { return }
        let window = harness.window
        defer { window.shutdown() }
        let folder = try project()
        defer { try? FileManager.default.removeItem(at: folder) }
        func shot(_ name: String) {
            guard let target = env["CHILLIT_ANDROID_SHOTS"] else { return }
            for _ in 0..<10 { harness.step() }
            if let image = ChillItIDE.visualCapture(harness.context, scaleOverride: 1) {
                ChillItIDE.writeBMP(width: image.width, height: image.height, bgra: image.bytes, to: target + "/\(name).bmp")
            }
        }
        window.open(path: folder.path)
        let sdk = try #require(AndroidSDK.locate())
        let serial = try #require(AndroidDevice.list(sdk: sdk).first { $0.id == env["CHILLIT_ANDROID_DEVICE"] }?.serial)
        // A page where nothing blinks.
        _ = try ProcessRunner.run(sdk.adb.path, ["-s", serial, "shell", "am start -S -a android.settings.DISPLAY_SETTINGS"])
        let pane = window.rightPanel.androidPane
        window.showRightTool(.android)
        let live = harness.run(until: { pane.screenView.hasPicture }, limit: 60)
        #expect(live)
        _ = harness.run(until: { false }, limit: 1)
        shot("4-screen")
        // A still screen sends nothing, so the window sleeps next to it.
        let rests = harness.sleeps()
        #expect(rests, "\(harness.wakeReport)")

        // A drag through the widget scrolls the device: new pictures arrive.
        let view = pane.screenView
        let x = view.bounds.midX
        _ = view.pointerDown(PointerEvent(position: CGPoint(x: x, y: view.bounds.height * 0.75)))
        for step in 1...40 {
            _ = view.pointerMoved(PointerEvent(position: CGPoint(x: x, y: view.bounds.height * (0.75 - 0.01 * CGFloat(step)))))
            harness.step()
            RunLoop.main.run(until: Date().addingTimeInterval(0.016))
        }
        _ = view.pointerUp(PointerEvent(position: CGPoint(x: x, y: view.bounds.height * 0.35)))
        _ = harness.run(until: { false }, limit: 1)
        shot("5-dragged")

        // What showing a moving screen costs this process.
        let swipes = Thread { _ = try? ProcessRunner.run(sdk.adb.path, ["-s", serial, "shell", "for i in 1 2 3 4 5; do input swipe 500 1800 500 700 400; input swipe 500 700 500 1800 400; done"]) }
        swipes.start()
        func cpu() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        }
        let before = cpu(), drawn = harness.frames
        let done = Date().addingTimeInterval(4)
        _ = harness.sleepsUntil({ Date() > done }, limit: 5)
        print("CPU while scrolling: \(Int((cpu() - before) / 4 * 100)) % of a core, \((harness.frames - drawn) / 4) frames per second")

        pane.show(.files)
        let listed = harness.run(until: { pane.files.contains { $0.name == "Download" } }, limit: 20)
        #expect(listed)
        let gone = !pane.screenView.hasPicture
        #expect(gone)
        shot("6-files")
        // A drop on a folder's row goes into that folder; a second one asks first.
        let dropped = FileManager.default.temporaryDirectory.appendingPathComponent("chillit drop \(UUID().uuidString.prefix(6)).txt")
        try Data("dropped".utf8).write(to: dropped)
        defer { try? FileManager.default.removeItem(at: dropped) }
        let remote = AndroidFiles(sdk: sdk, deviceID: try #require(env["CHILLIT_ANDROID_DEVICE"]))
        defer { try? remote.delete("/sdcard/Download/" + dropped.lastPathComponent) }
        let rowIndex = try #require(pane.files.firstIndex { $0.name == "Download" })
        let target = CGPoint(x: pane.absoluteFrame.minX + 80, y: pane.absoluteFrame.minY + 72 + 26 * (CGFloat(rowIndex) + 0.5))
        let accepted = harness.context.inputHandler.handleFileDrag(at: target)
        #expect(accepted)
        harness.step()
        shot("7-drag-over")
        let taken = harness.context.inputHandler.handleFileDrop([dropped.path], at: target)
        #expect(taken)
        func isThere() -> Bool { (try? remote.list("/sdcard/Download").contains { $0.name == dropped.lastPathComponent && $0.size == 7 }) == true }
        var lastCheck = Date()
        let copied = harness.run(until: {
            guard Date().timeIntervalSince(lastCheck) > 0.5 else { return false }
            lastCheck = Date()
            return isThere()
        }, limit: 20)
        #expect(copied)
        let sleeps = harness.sleeps()
        #expect(sleeps)
    }
}
