@testable import ChillItCore
import Foundation
import Synchronization
import Testing

/// End-to-end debugger check against local fixtures; runs only when CHILLIT_QA_FIXTURES is set.
/// `fixture/Plain` is `dotnet new console`, `fixture/Web` is `dotnet new webapi` (breakpoint on
/// `var app = builder.Build();`), `kotlin-fixture` is a Gradle Kotlin app.
struct LiveDebugProbe {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHILLIT_QA_FIXTURES"] != nil),
          arguments: ["fixture/Plain", "fixture/Web", "kotlin-fixture"])
    func stopsAtBreakpoint(project: String) throws {
        let directory = try #require(ProcessInfo.processInfo.environment["CHILLIT_QA_FIXTURES"])
        let root = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(project)
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let kind: RunConfiguration.Kind = project.hasPrefix("fixture/") ? .dotnet : .gradle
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
        let (path, line) = switch project {
        case "fixture/Plain": ("Program.cs", 0)
        case "fixture/Web": ("Program.cs", 6)
        default: ("src/main/kotlin/Main.kt", 4)
        }
        session.setBreakpoints(root.appendingPathComponent(path), [SourceBreakpoint(line: line)], send: false)
        try session.start()
        #expect(ready.wait(timeout: .now() + 35) == .success)
        let snapshot = state.withLock { $0 }
        #expect(snapshot.thread != nil, Comment(rawValue: snapshot.events.joined(separator: "\n")))
    }

    /// The web fixture must run like `dotnet run`: launch profile environment and project folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHILLIT_QA_FIXTURES"] != nil))
    func webAppUsesLaunchProfile() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["CHILLIT_QA_FIXTURES"])
        let root = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("fixture/Web")
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let config = try #require(RunConfigurations.detect(in: root).first { $0.kind == .dotnet && DebugPreparation.supports($0) })
        let launch = try DebugPreparation.prepare(config)
        #expect(launch.environment["ASPNETCORE_ENVIRONMENT"] == "Development")
        #expect(launch.environment["ASPNETCORE_URLS"]?.contains("localhost") == true)
        #expect(WorkspacePaths.display(launch.directory).lowercased() == WorkspacePaths.display(root).lowercased())

        let session = DebugSession(launch: launch)
        defer { session.stop() }
        let output = Mutex("")
        let started = DispatchSemaphore(value: 0)
        session.onEvent = { event in
            if case .output(_, let text) = event {
                let all = output.withLock { $0 += text; return $0 }
                if all.contains("Content root path") { started.signal() }
            }
            if case .terminated = event { started.signal() }
        }
        try session.start()
        #expect(started.wait(timeout: .now() + 35) == .success)
        let text = output.withLock { $0 }
        #expect(text.contains("Hosting environment: Development"), Comment(rawValue: text))
    }
}
