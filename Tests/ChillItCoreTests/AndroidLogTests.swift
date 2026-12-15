import Foundation
import Synchronization
import Testing
@testable import ChillItCore

struct AndroidLogTests {
    private func line(_ text: String) -> AndroidLogLine? { AndroidLogLine(Array(text.utf8)) }

    @Test func parsesLines() throws {
        let plain = try #require(line("12-16 01:17:36.905 10207  1633  6861 I FuseDaemon: Successfully deleted: rows\r"))
        #expect(plain.time == "12-16 01:17:36.905")
        #expect(plain.uid == 10207 && plain.pid == 1633 && plain.tid == 6861 && plain.level == .info)
        #expect(plain.tag == "FuseDaemon" && plain.message == "Successfully deleted: rows")
        let padded = try #require(line("12-16 01:17:36.905 u0_a218  1123  1123 E ashmem  : Pinning"))
        #expect(padded.uid == 10218 && padded.tag == "ashmem" && padded.level == .error)
        // Indentation of stack traces matters, and a tag may hold colons and spaces.
        #expect(line("12-16 01:17:36.905 root 1 1 W a:b c: \tat x.y(Z.java:3)")?.message == "\tat x.y(Z.java:3)")
        #expect(line("12-16 01:17:36.905 root 1 1 W a:b c: \tat x.y(Z.java:3)")?.tag == "a:b c")
        #expect(line("12-16 01:17:36.905 1000 1 1 D Empty: ")?.message == "")
        #expect(line("12-16 01:17:36.905 1000 1 1 D Empty:")?.tag == "Empty")
        #expect(line("--------- beginning of main") == nil)
        #expect(line("") == nil)
        #expect(line("12-16 01:17:36.905 1000 1") == nil)
    }

    @Test func searches() throws {
        let entry = try #require(line("12-16 01:17:36.905 10207 1 1 I OkHttp: GET https://Example.org/Путь 200"))
        func found(_ search: String) -> Bool { AndroidLogFilter.Query(search).matches(entry) }
        #expect(found("") && found("example.ORG") && found("get https") && found("okh") && found("путь"))
        #expect(!found("post") && !found("https get"))
        #expect(found("tag:http") && !found("tag:example") && found("tag:okhttp get") && !found("tag:okhttp post"))
        #expect(!found("-okhttp") && !found("get -200") && found("get -404") && found("-"))
        #expect(found("tag:room tag:okhttp"))
    }

    @Test func chattySystemDoesNotPushOutTheApp() throws {
        var store = AndroidLogStore(limit: 100)
        let app = try #require(line("12-16 01:17:36.905 10207 1 1 I App: mine")), system = try #require(line("12-16 01:17:36.905 1000 1 1 I Sys: noise"))
        store.append([app, app], keeping: 10207)
        for _ in 0..<100 { store.append(Array(repeating: system, count: 10), keeping: 10207) }
        #expect(store.lines.filter { $0.uid == 10207 }.count == 2)
        #expect(store.lines.count <= 120)
        store.append(Array(repeating: app, count: 500), keeping: 10207)
        #expect(store.lines.count == 100)
    }

    @Test func findsTheAppsUser() {
        #expect(AndroidLog.uid(of: "a.b", in: "package:a.b.c uid:10300\npackage:a.b uid:10301\n") == 10301)
        #expect(AndroidLog.uid(of: "a.b", in: "    userId=10077\n") == 10077)
        #expect(AndroidLog.uid(of: "a.b", in: "package:a.b.c uid:10300\n") == nil)
    }

    @Test func readsTheApplicationIDFromABuildScript() {
        #expect(AndroidModule.applicationID(inBuildScript: "android { namespace = \"a.b\"\n defaultConfig { applicationId = \"c.d\" } }") == "c.d")
        #expect(AndroidModule.applicationID(inBuildScript: "defaultConfig { applicationId 'c.d' }") == "c.d")
        #expect(AndroidModule.applicationID(inBuildScript: "android { namespace = \"a.b\" }") == "a.b")
        #expect(AndroidModule.applicationID(inBuildScript: "plugins {}") == nil)
    }

    private static let device = ProcessInfo.processInfo.environment["CHILLIT_ANDROID_DEVICE"]

    @Test(.enabled(if: device != nil), .timeLimit(.minutes(2))) func followsADevice() throws {
        let sdk = try #require(AndroidSDK.locate()), id = try #require(Self.device)
        let serial = try #require(AndroidDevice.connected(sdk: sdk).first { $0.id == id }?.serial)
        func shell(_ command: String) throws { _ = try ProcessRunner.run(sdk.adb.path, ["-s", serial, "shell", command]) }
        let woken = DispatchSemaphore(value: 0)
        let log = AndroidLog(sdk: sdk, deviceID: id, filter: .init(search: "tag:ChillItTest")) { woken.signal() }
        defer { log.stop() }
        var lines: [AndroidLogLine] = [], missing = false
        func wait(_ seconds: Double = 15, until done: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end {
                _ = woken.wait(timeout: .now() + 0.2)
                guard let update = log.take() else { continue }
                if update.isFresh { lines = []; missing = update.isAppMissing }
                lines += update.lines
            }
            return done()
        }
        log.start()
        let mark = UUID().uuidString
        Thread.sleep(forTimeInterval: 1)
        try shell("log -p w -t ChillItTest '\(mark) one'")
        #expect(wait { lines.contains { $0.message == "\(mark) one" && $0.level == .warning && $0.tag == "ChillItTest" } })
        log.setFilter(.init(level: .error, search: mark))
        #expect(wait { lines.isEmpty })
        // The shell writes as user 2000, whose package is com.android.shell.
        log.setFilter(.init(package: "com.android.shell", search: mark))
        #expect(wait { lines.count == 1 })
        log.setFilter(.init(package: "no.such.app"))
        #expect(wait { missing && lines.isEmpty })
        log.setPaused(true)
        Thread.sleep(forTimeInterval: 0.5)
        _ = log.take()
        try shell("log -p i -t ChillItTest '\(mark) two'")
        log.setFilter(.init(search: mark))
        Thread.sleep(forTimeInterval: 0.5)
        #expect(log.take() == nil)
        log.setPaused(false)
        #expect(wait { lines.count == 2 })
        log.clear()
        #expect(wait { lines.isEmpty })
    }
}
