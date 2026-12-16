import Foundation
import Synchronization

/// Shows a device's screen: starts a virtual device that is off, reads the screen as video over adb
/// and sends input back. Needs nothing installed on the device.
public final class AndroidScreen: Sendable {
    public enum Event: Sendable {
        /// What it is busy with before the first picture.
        case status(String)
        /// Video is coming; touches are in these pixels.
        case connected(width: Int, height: Int)
        /// A picture waits in `takeFrame()`.
        case frame
        /// The stream is over and will not come back.
        case failed(String)
    }

    private struct Stopped: Error {}

    private struct State {
        var stopped = false
        var processes: [ObjectIdentifier: Process] = [:]
        var video: Process?
        var input: AndroidInput?
        var size = (width: 0, height: 0)
        var frame: VideoFrame?
        var frames = 0
    }

    private let deviceID: String
    private let sdk: AndroidSDK
    private let hidesEmulator: Bool
    private let onEvent: @Sendable (Event) -> Void
    private let state = Mutex(State())

    public init(deviceID: String, sdk: AndroidSDK, hidesEmulator: Bool, onEvent: @escaping @Sendable (Event) -> Void) {
        self.deviceID = deviceID
        self.sdk = sdk
        self.hidesEmulator = hidesEmulator
        self.onEvent = onEvent
    }

    /// Turns a virtual device on when it is off.
    public func start() {
        let thread = Thread { [self] in
            do {
                try run()
            } catch is Stopped {
                // Whoever stopped it knows.
            } catch {
                guard !isStopped else { return }
                stop()
                onEvent(.failed(error.localizedDescription))
            }
        }
        thread.name = "ChillIt Android screen"
        thread.start()
    }

    public func stop() {
        let (processes, input) = state.withLock { state -> ([Process], AndroidInput?) in
            state.stopped = true
            defer { state.processes = [:]; state.video = nil; state.input = nil }
            return (Array(state.processes.values), state.input)
        }
        for process in processes where process.isRunning { process.terminate() }
        input?.close()
    }

    /// The newest picture, once.
    public func takeFrame() -> VideoFrame? { state.withLock { state in defer { state.frame = nil }; return state.frame } }
    public var input: AndroidInput? { state.withLock { $0.input } }

    private var isStopped: Bool { state.withLock { $0.stopped } }

    // MARK: - Stream

    private func run() throws {
        guard let device = AndroidDevice.list(sdk: sdk).first(where: { $0.id == deviceID }) else {
            throw DebugPreparation.Failure(L("The device is not connected."))
        }
        switch device.state {
        case .unauthorized: throw DebugPreparation.Failure(L("Allow USB debugging on the screen of \(device.title)."))
        case .offline where device.avd == nil: throw DebugPreparation.Failure(L("\(device.title) is offline. Reconnect it."))
        case .off:
            onEvent(.status(L("Starting \(device.title)…")))
            try AndroidEmulator.start(device, sdk: sdk, hidden: hidesEmulator)
        default: onEvent(.status(L("Connecting to \(device.title)…")))
        }
        let serial = try AndroidEmulator.waitUntilBooted(device, sdk: sdk, run: capture, pause: pause) {
            onEvent(.status(L("Waiting for \(device.title) to boot…")))
        }
        let input = try AndroidInput(sdk: sdk, serial: serial)
        guard state.withLock({ state in
            if !state.stopped { state.input = input }
            return !state.stopped
        }) else { input.close(); throw Stopped() }
        // A sleeping screen sends no picture.
        input.key(Key.wakeUp)

        let sizes = try watchSize(serial: serial)
        guard sizes.wait(timeout: .now() + 10) == .success else { throw DebugPreparation.Failure(L("\(device.title) does not answer.")) }
        try stream(serial: serial, title: device.title)
    }

    private enum Key { static let wakeUp = 224 }

    /// Follows the size of the screen, which changes when the device turns, and restarts the video
    /// in the new shape. The semaphore is signaled once the size is known.
    private func watchSize(serial: String) throws -> DispatchSemaphore {
        let known = DispatchSemaphore(value: 0)
        let (process, pipes) = try launch(["-s", serial, "shell", "while true; do dumpsys window displays | grep -m 1 'cur='; sleep 1; done"])
        let output = pipes.output
        let thread = Thread { [self] in
            let reader = PipeReader(output.fileHandleForReading) { process.isRunning }
            var text = ""
            while let data = reader.next() {
                text += String(decoding: data, as: UTF8.self)
                guard let end = text.lastIndex(where: \.isNewline) else { continue }
                let size = text[..<end].split(whereSeparator: \.isNewline).last.flatMap { Self.displaySize(String($0)) }
                text = String(text[text.index(after: end)...])
                guard let size else { continue }
                let (changed, video) = state.withLock { state -> (Bool, Process?) in
                    guard state.size != size else { return (false, nil) }
                    state.size = size
                    return (true, state.video)
                }
                if changed {
                    known.signal()
                    if let video, video.isRunning { video.terminate() }
                }
            }
        }
        thread.name = "ChillIt Android display"
        thread.start()
        return known
    }

    /// `init=1080x2400 420dpi cur=2400x1080 app=…`: the size as the device is held now.
    static func displaySize(_ line: String) -> (width: Int, height: Int)? {
        guard let match = line.firstMatch(of: /cur=(\d+)x(\d+)/), let width = Int(match.1), let height = Int(match.2),
              width > 0, height > 0 else { return nil }
        return (width, height)
    }

    /// Video size for a screen: at most 1600 pixels long, in steps every encoder accepts.
    static func videoSize(_ size: (width: Int, height: Int), limit: Int = 1600) -> (width: Int, height: Int) {
        let scale = min(1, Double(limit) / Double(max(size.width, size.height)))
        func step(_ side: Int) -> Int { max(16, Int((Double(side) * scale / 8).rounded()) * 8) }
        return (step(size.width), step(size.height))
    }

    private func stream(serial: String, title: String) throws {
        var limit = 1600, failures = 0
        while true {
            let size = state.withLock { $0.size }
            let before = state.withLock { $0.frames }
            let video = Self.videoSize(size, limit: limit)
            onEvent(.connected(width: size.width, height: size.height))
            let message = try record(serial: serial, size: video)
            guard !isStopped else { throw Stopped() }
            // The recording ends by itself after three minutes, and when the screen turns.
            if state.withLock({ $0.frames }) > before || state.withLock({ $0.size }) != size {
                failures = 0
                continue
            }
            failures += 1
            // Some encoders do not take a size this large.
            limit = 1280
            guard failures < 4 else {
                throw DebugPreparation.Failure(L("\(title) sends no video.") + (message.isEmpty ? "" : "\n" + message))
            }
            try pause(0.5)
        }
    }

    /// Reads one recording to its end and returns what the device said about a failure.
    private func record(serial: String, size: (width: Int, height: Int)) throws -> String {
        let (process, pipes) = try launch(["-s", serial, "exec-out", "screenrecord --output-format=h264 --size \(size.width)x\(size.height) --bit-rate 12000000 - 2>/dev/null"],
                                          captureError: true)
        state.withLock { $0.video = process }
        let stream = ByteQueue()
        let output = pipes.output
        let reading = Thread {
            let reader = PipeReader(output.fileHandleForReading) { process.isRunning }
            while let data = reader.next() { stream.put(data) }
            stream.finish()
        }
        reading.name = "ChillIt Android video"
        reading.start()

        var splitter = NALSplitter()
        let decoder = try H264Decoder()
        while true {
            switch stream.take(timeout: splitter.hasPending ? 0.02 : nil) {
            case .data(let data):
                for unit in splitter.append(data) { try show(decoder.decode(unit)) }
                // Cut in the middle of a picture: the ones after it would be broken too.
                if splitter.lostSync, process.isRunning { process.terminate() }
            case .idle:
                if let unit = splitter.flush() { try show(decoder.decode(unit)) }
            case .ended:
                if let unit = splitter.flush() { try show(decoder.decode(unit)) }
                let message = pipes.error.map { String(decoding: $0.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) } ?? ""
                process.waitUntilExit()
                forget(process)
                return message.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func show(_ frame: VideoFrame?) throws {
        guard let frame else { return }
        let isNew = try state.withLock { state in
            guard !state.stopped else { throw Stopped() }
            defer { state.frame = frame; state.frames += 1 }
            return state.frame == nil
        }
        // One wake per picture taken: a slow window skips pictures instead of queueing them.
        if isNew { onEvent(.frame) }
    }

    // MARK: - Processes

    private func pause(_ seconds: Double) throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if isStopped { throw Stopped() }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private func launch(_ arguments: [String], captureError: Bool = false) throws -> (Process, FileIOGate.LaunchedPipes) {
        let process = Process()
        process.executableURL = sdk.adb
        process.arguments = arguments
        let pipes = try state.withLock { state in
            guard !state.stopped else { throw Stopped() }
            let pipes = try FileIOGate.launch(process, input: false, captureError: captureError)
            state.processes[ObjectIdentifier(process)] = process
            return pipes
        }
        return (process, pipes)
    }

    private func forget(_ process: Process) {
        state.withLock {
            $0.processes[ObjectIdentifier(process)] = nil
            if $0.video === process { $0.video = nil }
        }
    }

    private func capture(_ command: [String]) throws -> String {
        guard !isStopped else { throw Stopped() }
        return try ProcessRunner.run(command[0], Array(command.dropFirst())).stdoutText
    }
}

/// Bytes on their way from the reading thread to the decoding one.
private final class ByteQueue: Sendable {
    enum Item { case data(Data), idle, ended }

    private let state = Mutex<(data: Data, ended: Bool)>((Data(), false))
    private let signal = DispatchSemaphore(value: 0)

    func put(_ data: Data) {
        state.withLock { $0.data.append(data) }
        signal.signal()
    }

    func finish() {
        state.withLock { $0.ended = true }
        signal.signal()
    }

    /// Everything that arrived; `idle` when nothing did within `timeout`.
    func take(timeout: Double?) -> Item {
        while true {
            let (data, ended) = state.withLock { state in
                defer { state.data = Data() }
                return (state.data, state.ended)
            }
            if !data.isEmpty { return .data(data) }
            if ended { return .ended }
            if let timeout {
                // An earlier signal may belong to bytes already taken; then this only looks again.
                let deadline = DispatchTime.now() + timeout
                while state.withLock({ $0.data.isEmpty && !$0.ended }) {
                    if signal.wait(timeout: deadline) == .timedOut { return .idle }
                }
            } else {
                signal.wait()
            }
        }
    }
}
