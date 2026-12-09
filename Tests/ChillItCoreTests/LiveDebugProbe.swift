@testable import ChillItCore
import Foundation
import Synchronization
import Testing

/// End-to-end debugger check against local fixtures; runs only when CHILLIT_QA_FIXTURES is set.
struct LiveDebugProbe {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHILLIT_QA_FIXTURES"] != nil),
          arguments: ["fixture/Plain", "kotlin-fixture"])
    func stopsAtBreakpoint(project: String) throws {
        let directory = try #require(ProcessInfo.processInfo.environment["CHILLIT_QA_FIXTURES"])
        let root = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(project)
        let kind: RunConfiguration.Kind = project.hasSuffix("Plain") ? .dotnet : .gradle
        let config = try #require(RunConfigurations.detect(in: root).first { $0.kind == kind && DebugPreparation.supports($0) })
        let session = DebugSession(launch: try DebugPreparation.prepare(config))
        defer { session.stop() }
        let state = Mutex((events: [String](), thread: Int?.none))
        let ready = DispatchSemaphore(value: 0)
        session.onEvent = { event in
            state.withLock { value in
                value.events.append(String(describing: event))
                if case .stopped(let thread, _, _) = event { value.thread = thread }
            }
            switch event {
            case .stopped, .terminated, .failed: ready.signal()
            default: break
            }
        }
        let path = kind == .dotnet ? "Program.cs" : "src/main/kotlin/Main.kt"
        session.setBreakpoints(root.appendingPathComponent(path), [SourceBreakpoint(line: kind == .dotnet ? 1 : 4)], send: false)
        try session.start()
        #expect(ready.wait(timeout: .now() + 35) == .success)
        let snapshot = state.withLock { $0 }
        #expect(snapshot.thread != nil, Comment(rawValue: snapshot.events.joined(separator: "\n")))
    }
}
