@testable import ChillItCore
import Foundation
import Synchronization
import Testing

struct DebugExceptionTests {
    @Test func everyAdapterHasItsOwnNames() {
        let adapters = [["raised", "uncaught", "userUnhandled"], ["all", "uncaught"], ["all", "user-unhandled"], ["caught", "uncaught"],
                        ["cpp_catch", "cpp_throw", "swift_catch", "swift_throw"]]
        #expect(adapters.map { DebugExceptions.uncaught.filters(among: $0) } == [["uncaught", "userUnhandled"], ["uncaught"], ["user-unhandled"], ["uncaught"], []])
        #expect(adapters.map { DebugExceptions.all.filters(among: $0) }
            == [["raised", "uncaught", "userUnhandled"], ["all", "uncaught"], ["all", "user-unhandled"], ["caught", "uncaught"], ["cpp_throw", "swift_throw"]])
        #expect(DebugExceptions.never.filters(among: ["all"]).isEmpty)
    }

    #if os(macOS)
    /// A Swift program throws and catches: only "every exception" stops there.
    @Test(.enabled(if: ProcessRunner.locate("swiftc") != nil), .timeLimit(.minutes(3)), arguments: [DebugExceptions.all, .uncaught])
    func stopsWhereSwiftThrows(mode: DebugExceptions) throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("throws-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("main.swift")
        try FileIOGate.write(Data("struct Broken: Error {}\nfunc work() throws { throw Broken() }\ndo { try work() } catch { print(\"caught\") }\n".utf8), to: source)
        try #require(ProcessRunner.run("swiftc", ["-g", "-Onone", "main.swift", "-o", "app"], in: folder).succeeded)
        let session = DebugSession(launch: DebugLaunch(adapter: .lldb, program: folder.appendingPathComponent("app"), directory: folder))
        let done = DispatchSemaphore(value: 0)
        let events = Mutex<[String]>([])
        session.onEvent = { event in
            events.withLock { $0.append("\(event)") }
            switch event {
            case .stopped, .terminated, .failed: done.signal()
            default: break
            }
        }
        session.stopAtExceptions(mode, send: false)
        try session.start()
        defer { session.stop() }
        #expect(done.wait(timeout: .now() + 90) == .success)
        let log = events.withLock { $0 }
        #expect(log.contains { $0.hasPrefix("stopped") } == (mode == .all), Comment(rawValue: log.joined(separator: "\n")))
    }
    #endif
}
