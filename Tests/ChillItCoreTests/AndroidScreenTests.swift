@testable import ChillItCore
import Foundation
import Synchronization
import Testing

struct AndroidScreenTests {
    /// Two red and two blue pictures, 64x48.
    private static let video = Data(base64Encoded: "AAAAAWdCwArZBHsBEAAAAwAQAAADAUDxImSAAAAAAWjLg8sgAAABZYiEDvEYoAAmdxwABGVjgACnhJycnXXXXXXXXgAAAAFBmjgb42AAAAABZ0LACtkEewEQAAADABAAAAMBQPEiZIAAAAABaMuDyyAAAAFliIIBDxGKAAL48cAAWEI4AAhsycnJ111111114AAAAAFBmjgb42A=")!

    @Test(arguments: [1, 7, 64, 100_000]) func splitsAndDecodesTheStream(chunk: Int) throws {
        var splitter = NALSplitter(), units: [[UInt8]] = []
        let bytes = Self.video
        for start in stride(from: 0, to: bytes.count, by: chunk) {
            units += splitter.append(Data(bytes[start..<min(start + chunk, bytes.count)]))
        }
        #expect(splitter.hasPending)
        let rest = splitter.flush()
        units += [try #require(rest)]
        #expect(!splitter.hasPending)
        #expect(!splitter.lostSync)

        #if os(Linux)
        // Linux decodes with the system's FFmpeg, which may be missing.
        // CI installs it and sets CHILLIT_REQUIRE_FFMPEG, so there the decoder must load.
        guard let decoder = try? H264Decoder() else {
            #expect(ProcessInfo.processInfo.environment["CHILLIT_REQUIRE_FFMPEG"] == nil)
            return
        }
        #else
        let decoder = try H264Decoder()
        #endif
        let frames = try units.compactMap(decoder.decode)
        #expect(frames.count == 4)
        let first = try #require(frames.first), last = try #require(frames.last)
        #expect(first.width == 64 && first.height == 48 && first.bytes.count == 64 * 48 * 4)
        let middle = (24 * 64 + 32) * 4
        #expect(first.bytes[middle + 2] > 200 && first.bytes[middle] < 60)   // BGRA: red
        #expect(last.bytes[middle] > 200 && last.bytes[middle + 2] < 60)     // blue
    }

    @Test func noticesAFlushInsideAUnit() {
        var splitter = NALSplitter()
        _ = splitter.append(Data([0, 0, 0, 1, 0x41, 5, 6]))
        let unit = splitter.flush()
        #expect(unit == [0x41, 5, 6])
        _ = splitter.append(Data([7, 8, 9]))
        #expect(splitter.lostSync)
    }

    @Test func readsTheScreenSize() {
        let size = AndroidScreen.displaySize("    init=1080x2400 420dpi cur=2400x1080 app=2400x1017 rng=1080x1017-2400x2337")
        #expect(size?.width == 2400 && size?.height == 1080)
        #expect(AndroidScreen.displaySize("nothing") == nil)
        #expect(AndroidScreen.videoSize((1080, 2400)) == (720, 1600))
        #expect(AndroidScreen.videoSize((2340, 1080)) == (1600, 736))
        #expect(AndroidScreen.videoSize((320, 480)) == (320, 480))
    }

    @Test func piledUpInputCollapses() {
        var queue: [AndroidInput.Command] = []
        for command in [.touch(.down, 1, 1), .touch(.move, 2, 2), .touch(.move, 3, 3), .touch(.up, 3, 3),
                        .text("a"), .text("b c"), .key(66)] as [AndroidInput.Command] { AndroidInput.add(command, to: &queue) }
        #expect(queue == [.touch(.down, 1, 1), .touch(.move, 3, 3), .touch(.up, 3, 3), .text("ab c"), .key(66)])
        #expect(AndroidInput.Command.text("it's $HOME").line == "i text 'it'\\''s%s$HOME'")
    }

    @Test func readsDeviceFiles() {
        let files = AndroidFiles.parse("81b0 2048 1765800000 ./b file.txt\n41f8 4096 1765800000 ./Download\n81b0 1 1765800000 ./a.txt\nstat: broken\n")
        #expect(files.map(\.name) == ["Download", "a.txt", "b file.txt"])
        #expect(files.map(\.isDirectory) == [true, false, false])
        #expect(files[2].size == 2048)
        #expect(AndroidFiles.parent(of: "/sdcard/Download") == "/sdcard")
        #expect(AndroidFiles.parent(of: "/sdcard") == "/")
        #expect(AndroidFiles.join("/", "a") == "/a" && AndroidFiles.join("/sdcard", "a") == "/sdcard/a")
    }

    // MARK: - On a device: CHILLIT_ANDROID_DEVICE is an `AndroidDevice.id`

    private static let device = ProcessInfo.processInfo.environment["CHILLIT_ANDROID_DEVICE"]

    @Test(.enabled(if: device != nil), .timeLimit(.minutes(5))) func streamsAndTakesInput() throws {
        let sdk = try #require(AndroidSDK.locate())
        let events = Mutex<(size: (Int, Int)?, failure: String?)>((nil, nil))
        let screen = AndroidScreen(deviceID: try #require(Self.device), sdk: sdk, hidesEmulator: true) { event in
            switch event {
            case .status(let text): print(text)
            case .connected(let width, let height): events.withLock { $0.size = (width, height) }
            case .frame: break
            case .failed(let text): events.withLock { $0.failure = text }
            }
        }
        screen.start()
        defer { screen.stop() }
        func frames(for seconds: Double, until: Int = .max) -> [VideoFrame] {
            var result: [VideoFrame] = []
            let end = Date().addingTimeInterval(seconds)
            while Date() < end, result.count < until, events.withLock({ $0.failure == nil }) {
                if let frame = screen.takeFrame() { result.append(frame) }
                Thread.sleep(forTimeInterval: 0.004)
            }
            return result
        }
        let first = frames(for: 120, until: 1)
        #expect(events.withLock { $0.failure } == nil)
        #expect(first.count == 1)
        let size = try #require(events.withLock { $0.size })
        let input = try #require(screen.input)
        let adb = sdk.adb.path, serial = try #require(AndroidDevice.connected(sdk: sdk).first { $0.id == Self.device }?.serial)
        _ = try ProcessRunner.run(adb, ["-s", serial, "shell", "am start -S -a android.settings.SETTINGS"])
        _ = frames(for: 2)
        // Drags the list of settings up for a second.
        let began = Date()
        var moving = 0, delay: Double?
        input.touch(.down, x: size.0 / 2, y: size.1 * 3 / 4)
        for step in 1...60 {
            input.touch(.move, x: size.0 / 2, y: size.1 * 3 / 4 - size.1 * step / 120)
            let seen = frames(for: 0.016).count
            moving += seen
            if seen > 0, delay == nil { delay = Date().timeIntervalSince(began) }
        }
        input.touch(.up, x: size.0 / 2, y: size.1 / 4)
        print("pictures while dragging: \(moving), first after \(Int((delay ?? 0) * 1000)) ms")
        #expect(moving > 5)

        // Typing, the wheel, and a turned screen.
        func shell(_ command: String) throws -> String { try ProcessRunner.run(adb, ["-s", serial, "shell", command]).stdoutText }
        _ = try shell("am start -S -a android.settings.APP_SEARCH_SETTINGS")
        _ = frames(for: 2)
        #expect(input.type("wi-fi it's 5%"))
        #expect(!input.type("привет"))
        _ = frames(for: 2)
        let typed = try shell("uiautomator dump /sdcard/chillit-ui.xml >/dev/null; cat /sdcard/chillit-ui.xml; rm /sdcard/chillit-ui.xml")
        #expect(typed.contains("wi-fi it's 5%"))
        input.key(4); input.key(4)
        _ = try shell("am start -S -a android.settings.SETTINGS")
        _ = frames(for: 2)
        var wheel = 0
        for _ in 1...30 {
            input.scroll(x: size.0 / 2, y: size.1 / 2, by: -size.1 / 60, in: size)
            wheel += frames(for: 0.016).count
        }
        wheel += frames(for: 0.5).count
        #expect(wheel > 5)

        let rotation = try shell("settings get system accelerometer_rotation; settings get system user_rotation").split(whereSeparator: \.isNewline)
        defer {
            _ = try? shell("settings put system accelerometer_rotation \(rotation.first ?? "0"); settings put system user_rotation \(rotation.last ?? "0")")
        }
        _ = try shell("settings put system accelerometer_rotation 0; settings put system user_rotation 1")
        let turned = frames(for: 8)
        let wide = try #require(turned.last)
        #expect(wide.width > wide.height)
        #expect(events.withLock { $0.size.map { $0.0 > $0.1 } } == true)
    }

    @Test(.enabled(if: device != nil)) func copiesFilesBothWays() throws {
        let files = AndroidFiles(sdk: try #require(AndroidSDK.locate()), deviceID: try #require(Self.device))
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-files-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: local.appendingPathComponent("back"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: local) }
        let name = "it's a файл.txt"
        try Data("привет".utf8).write(to: local.appendingPathComponent(name))
        let folder = AndroidFiles.join(AndroidFiles.home, "Download/chillit test's")
        try files.makeFolder(folder)
        defer { try? files.delete(folder) }
        try files.push([local.appendingPathComponent(name)], to: folder, replacing: false)
        #expect(throws: AndroidFiles.Conflict.self) { try files.push([local.appendingPathComponent(name)], to: folder, replacing: false) }
        try files.push([local.appendingPathComponent(name)], to: folder, replacing: true)
        let listed = try files.list(folder)
        #expect(listed.map(\.name) == [name])
        #expect(listed.first?.size == 12)
        try files.pull(AndroidFiles.join(folder, name), to: local.appendingPathComponent("back"))
        #expect(try String(contentsOf: local.appendingPathComponent("back/" + name), encoding: .utf8) == "привет")
        try files.delete(folder)
        #expect(throws: (any Error).self) { try files.list(folder) }
        #expect(try files.list(AndroidFiles.home).contains { $0.name == "Download" && $0.isDirectory })
    }
}
