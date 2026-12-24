#if os(macOS)
import AlloyApp
import AlloyUI
@testable import ChillItCore
@testable import ChillItIDE
import Foundation
import Synchronization
import Testing

@MainActor @Suite(.serialized) struct UpdateWindowTests {
    /// Answers in place of the server. The download waits at 40 % until the test lets it go on.
    private final class Server: Sendable {
        let version = Mutex("0.9.2")
        let fails = Mutex(false)
        let goesOn = Mutex(false)

        @MainActor func source(package: AppUpdate.Package = .disk) -> UpdateController.Source {
            .init(installed: AppVersion("0.9.1"), package: package, latest: {
                if self.fails.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
                let version = try #require(AppVersion(self.version.withLock { $0 }))
                let page = try #require(URL(string: "https://github.com/Damirka1/ChillIt-IDE/releases/tag/v\(version)"))
                let file = AppRelease.File(name: "ChillIt-\(version).dmg", url: page, size: 1000, sha256: "")
                return AppRelease(version: version, page: page, files: [package.rawValue: file])
            }, download: { file, progress in
                progress(400)
                while !self.goesOn.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
                if self.fails.withLock({ $0 }) { throw URLError(.networkConnectionLost) }
                progress(1000)
                return URL(fileURLWithPath: "/nowhere/" + file.name)
            })
        }
    }

    private func open(_ server: Server, size: CGSize = CGSize(width: 1280, height: 800), appearance: Appearance = .dark) throws -> WindowProject? {
        guard let project = try WindowProject(size: size, appearance: appearance, { folder in
            try Data("print(1)\n".utf8).write(to: folder.appendingPathComponent("main.py"))
        }) else { return nil }
        project.window.updates.source = server.source()
        return project
    }

    @Test(.timeLimit(.minutes(2))) func bringsAnUpdate() throws {
        let server = Server()
        for (size, appearance, name) in [(CGSize(width: 1280, height: 800), Appearance.dark, "dark"), (CGSize(width: 900, height: 600), .light, "light")] {
            server.goesOn.withLock { $0 = false }
            guard let project = try open(server, size: size, appearance: appearance) else { return }
            defer { project.close() }
            let updates = project.window.updates
            project.steps()
            let hidden = updates.button.frame.width
            #expect(hidden == 0)

            updates.check(isAsked: false)
            let isFound = project.run(until: { updates.state == .available })
            #expect(isFound)
            project.steps()
            let width = updates.button.frame.width, told = project.texts(in: project.window.notifications)
            #expect(width == 28 && told.contains(L("ChillIt IDE \("0.9.2") is available")))
            project.harness.shot("update-found-\(name)")

            try project.click(L("Download"), in: project.window.notifications)
            let isLoading = project.run(until: { updates.state == .downloading(percent: 40) })
            #expect(isLoading)
            project.steps()
            project.harness.shot("update-loading-\(name)")

            server.goesOn.withLock { $0 = true }
            let isReady = project.run(until: { if case .ready = updates.state { true } else { false } })
            #expect(isReady)
            project.steps()
            let ready = project.texts(in: project.window.notifications)
            #expect(ready.contains(L("ChillIt IDE \("0.9.2") is downloaded")))
            project.harness.shot("update-ready-\(name)")

            var installed: URL?
            updates.onInstall = { installed = $0 }
            try project.click(L("Quit and Install"), in: project.window.notifications)
            let file = installed?.lastPathComponent
            #expect(file == "ChillIt-0.9.2.dmg")
        }
    }

    @Test(.timeLimit(.minutes(2))) func tellsOnceAndIsSilentWithoutANetwork() throws {
        let server = Server()
        guard let project = try open(server) else { return }
        defer { project.close() }
        let updates = project.window.updates
        var titles: [String] = []
        updates.onMessage = { titles.append($0.title) }

        server.fails.withLock { $0 = true }
        updates.check(isAsked: false)
        updates.check(isAsked: true)
        let isAnswered = project.run(until: { !titles.isEmpty })
        project.steps()
        #expect(isAnswered && titles == [L("Could not check for updates")])

        server.fails.withLock { $0 = false }
        titles = []
        updates.check(isAsked: false)
        let isFound = project.run(until: { updates.state == .available })
        updates.check(isAsked: false)
        _ = project.run(until: { false }, limit: 0.3)
        #expect(isFound && titles == [L("ChillIt IDE \("0.9.2") is available")])

        // The version was taken back.
        server.version.withLock { $0 = "0.9.1" }
        titles = []
        updates.check(isAsked: true)
        let isGone = project.run(until: { updates.state == .none })
        #expect(isGone && titles == [L("ChillIt IDE is up to date")])
    }

    @Test(.timeLimit(.minutes(2))) func cancelsAndTriesAgain() throws {
        let server = Server()
        guard let project = try open(server) else { return }
        defer { project.close() }
        let updates = project.window.updates
        var titles: [String] = []
        updates.onMessage = { titles.append($0.title) }
        updates.check(isAsked: false)
        let isFound = project.run(until: { updates.state == .available })
        #expect(isFound)
        project.steps()

        try project.click(L("Update to \("0.9.2")"))
        let isLoading = project.run(until: { updates.state == .downloading(percent: 40) })
        #expect(isLoading)
        project.steps()
        try project.click(L("Downloading \("0.9.2"): \(40) %"))
        project.steps()
        project.harness.shot("update-menu")
        titles = []
        try project.click(L("Cancel Download"))
        let isCancelled = project.run(until: { updates.state == .available })
        #expect(isCancelled && titles.isEmpty)

        server.fails.withLock { $0 = true }
        server.goesOn.withLock { $0 = true }
        updates.press()
        let isTold = project.run(until: { !titles.isEmpty })
        #expect(isTold && titles == [L("The update was not downloaded")] && updates.state == .available)
    }
}
#endif
