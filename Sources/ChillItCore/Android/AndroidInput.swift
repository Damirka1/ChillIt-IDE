import Foundation
import Synchronization

/// Sends touches and keys to a device through one long-lived `adb shell`.
///
/// The device answers every command, and the next is sent after the answer. Moves that pile up
/// meanwhile collapse into the latest, so a drag follows the finger instead of lagging behind.
public final class AndroidInput: Sendable {
    public enum Touch: String, Sendable { case down = "DOWN", move = "MOVE", up = "UP" }

    enum Command: Equatable {
        case touch(Touch, Int, Int)
        case key(Int)
        case text(String)

        var line: String {
            switch self {
            case .touch(let touch, let x, let y): "i motionevent \(touch.rawValue) \(x) \(y)"
            case .key(let code): "i keyevent \(code)"
            case .text(let text): "i text " + AndroidInput.quoted(text.replacingOccurrences(of: " ", with: "%s"))
            }
        }
    }

    private struct State {
        var queue: [Command] = []
        var closed = false
        /// Where the pointer holds the screen. Closing lifts it, or the device stays "touched".
        var held: (x: Int, y: Int)?
        /// The wheel acts as a finger: where it is and when it last moved.
        var wheel: (x: Int, y: Int, time: Date)?
    }

    private let process = Process()
    private let state = Mutex(State())
    private let signal = DispatchSemaphore(value: 0)

    init(sdk: AndroidSDK, serial: String) throws {
        process.executableURL = sdk.adb
        process.arguments = ["-s", serial, "shell"]
        let pipes = try FileIOGate.launch(process, input: true, captureError: false)
        guard let input = pipes.input?.fileHandleForWriting else { return }
        let output = pipes.output
        let thread = Thread { [self] in
            // `cmd input` takes 20 ms, the `input` program of older systems ten times as long.
            var lines = ["if cmd -l 2>/dev/null | grep -qw input; then i() { cmd input \"$@\"; }; else i() { input \"$@\"; }; fi"]
            let reader = PipeReader(output.fileHandleForReading) { [process] in process.isRunning }
            while true {
                for line in lines {
                    guard (try? input.write(contentsOf: Data("\(line) >/dev/null 2>&1 </dev/null; echo .\n".utf8))) != nil,
                          reader.next() != nil else {
                        state.withLock { $0.closed = true; $0.queue = []; $0.held = nil; $0.wheel = nil }
                        if process.isRunning { process.terminate() }
                        return
                    }
                }
                guard let next = nextCommand() else { break }
                lines = [next.line]
            }
            try? input.close()
            if process.isRunning { process.terminate() }
        }
        thread.name = "ChillIt Android input"
        thread.start()
    }

    /// Lifts the finger and ends the session; what else waits is dropped.
    public func close() {
        state.withLock { state in
            guard !state.closed else { return }
            state.closed = true
            let finger = state.held ?? state.wheel.map { ($0.x, $0.y) }
            state.queue = finger.map { [.touch(.up, $0.x, $0.y)] } ?? []
            state.wheel = nil
        }
        signal.signal()
    }

    // MARK: - What the panel sends

    public func touch(_ touch: Touch, x: Int, y: Int) { send(.touch(touch, x, y)) }
    /// An Android `KEYCODE_…` value.
    public func key(_ code: Int) { send(.key(code)) }

    /// Types `text`. Android's `input` knows only what a US keyboard types; returns false when
    /// something had to be left out.
    public func type(_ text: String) -> Bool {
        let typed = text.filter { $0.isASCII && !$0.isNewline && $0 != "\t" }
        if !typed.isEmpty { send(.text(typed)) }
        return typed.count == text.count
    }

    /// Turns wheel steps into a finger that drags the content, inside a screen of `size`.
    public func scroll(x: Int, y: Int, by delta: Int, in size: (width: Int, height: Int)) {
        guard delta != 0, size.height > 0 else { return }
        state.withLock { state in
            guard !state.closed, state.held == nil else { return }
            let margin = size.height / 20
            var finger = state.wheel.map { (x: $0.x, y: $0.y) }
            if finger == nil {
                finger = (x, min(max(y, margin), size.height - margin))
                Self.add(.touch(.down, finger!.x, finger!.y), to: &state.queue)
            }
            let next = finger!.y + delta
            if next < margin || next > size.height - margin {
                // Out of room: lift the finger and go on with the next step.
                Self.add(.touch(.up, finger!.x, finger!.y), to: &state.queue)
                state.wheel = nil
            } else {
                Self.add(.touch(.move, finger!.x, next), to: &state.queue)
                state.wheel = (finger!.x, next, Date())
            }
        }
        signal.signal()
    }

    func send(_ command: Command) {
        state.withLock { state in
            guard !state.closed else { return }
            if let wheel = state.wheel {
                Self.add(.touch(.up, wheel.x, wheel.y), to: &state.queue)
                state.wheel = nil
            }
            if case .touch(let touch, let x, let y) = command { state.held = touch == .up ? nil : (x, y) }
            Self.add(command, to: &state.queue)
        }
        signal.signal()
    }

    static func add(_ command: Command, to queue: inout [Command]) {
        switch (queue.last, command) {
        case (.touch(.move, _, _), .touch(.move, _, _)): queue[queue.count - 1] = command
        case (.text(let before), .text(let more)): queue[queue.count - 1] = .text(before + more)
        default: queue.append(command)
        }
    }

    private func nextCommand() -> Command? {
        while true {
            let (command, closed, waits) = state.withLock { state -> (Command?, Bool, Bool) in
                if !state.queue.isEmpty { return (state.queue.removeFirst(), false, false) }
                if state.closed { return (nil, true, false) }
                // A resting wheel lifts the finger, so the content does not stay held.
                if let wheel = state.wheel, Date().timeIntervalSince(wheel.time) > 0.12 {
                    state.wheel = nil
                    return (.touch(.up, wheel.x, wheel.y), false, false)
                }
                return (nil, false, state.wheel != nil)
            }
            if closed { return nil }
            if let command { return command }
            if waits { _ = signal.wait(timeout: .now() + 0.04) } else { signal.wait() }
        }
    }

    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
