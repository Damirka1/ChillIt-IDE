import ChillItCore
import Foundation
import Synchronization
import Testing

struct DebugSessionTests {
    private static var hasDebugpy: Bool {
        #if os(Windows)
        let python = ProcessRunner.locate("python") != nil ? "python" : "py"
        #else
        let python = ProcessRunner.locate("python3") != nil ? "python3" : "python"
        #endif
        guard let output = try? ProcessRunner.run(python, ["-c", "import debugpy"]) else { return false }
        return output.succeeded
    }

    /// The acceptance scenario from the spec: a loop, condition `i == 3`, stop on
    /// iteration 3 and read the variable.
    @Test(.enabled(if: DebugSessionTests.hasDebugpy))
    func conditionalBreakpointStopsOnThirdIteration() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dap-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("loop.py")
        try FileIOGate.write(Data("total = 0\nfor i in range(6):\n    total += i\nprint('done', total)\n".utf8), to: script)

        let session = DebugSession(launch: DebugLaunch(adapter: .debugpy, program: script, directory: folder))
        let stopped = DispatchSemaphore(value: 0)
        let ended = DispatchSemaphore(value: 0)
        let stoppedThread = Mutex<Int?>(nil)
        let output = Mutex("")
        session.onEvent = { event in
            switch event {
            case .stopped(let thread, _, _):
                stoppedThread.withLock { $0 = thread }
                stopped.signal()
            case .output(_, let text):
                output.withLock { $0 += text }
            case .terminated:
                ended.signal()
            default:
                break
            }
        }
        session.setBreakpoints(script, [SourceBreakpoint(line: 2, condition: "i == 3")], send: false)
        try session.start()
        #expect(stopped.wait(timeout: .now() + 60) == .success)
        let thread = try #require(stoppedThread.withLock { $0 })

        let frames = Mutex<[DebugStackFrame]>([])
        let gotFrames = DispatchSemaphore(value: 0)
        session.stackTrace(thread: thread) { result in
            frames.withLock { $0 = result }
            gotFrames.signal()
        }
        #expect(gotFrames.wait(timeout: .now() + 20) == .success)
        let top = try #require(frames.withLock { $0.first })
        #expect(top.line == 2)
        #expect(top.url?.lastPathComponent == "loop.py")

        let variables = Mutex<[DebugVariable]>([])
        let gotVariables = DispatchSemaphore(value: 0)
        session.variables(frame: top.id) { result in
            variables.withLock { $0 = result }
            gotVariables.signal()
        }
        #expect(gotVariables.wait(timeout: .now() + 20) == .success)
        #expect(variables.withLock { $0 }.first { $0.name == "i" }?.value == "3")

        session.resume(thread: thread)
        #expect(ended.wait(timeout: .now() + 30) == .success)
        #expect(output.withLock { $0 }.contains("done 15"))
        session.stop()
    }
}
