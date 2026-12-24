@testable import ChillItCore
import Foundation
import Testing

struct ProcessTreeMetricsTests {
    private typealias Entry = ProcessTreeSampler.Entry

    @Test
    func collectsDescendantsOnly() {
        let entries = [
            Entry(pid: 1, parent: 0, name: "ide", threads: 30),
            Entry(pid: 10, parent: 1, name: "cmd.exe", threads: 1),
            Entry(pid: 11, parent: 10, name: "dotnet.exe", threads: 20),
            Entry(pid: 12, parent: 11, name: "App.exe", threads: 25),
            Entry(pid: 20, parent: 1, name: "csharp-ls.exe", threads: 8),
            // A process that names itself as parent must not loop.
            Entry(pid: 30, parent: 30, name: "odd", threads: 1)
        ]
        #expect(Set(ProcessTreeSampler.descendants(of: 10, in: entries).map(\.pid)) == [10, 11, 12])
        #expect(ProcessTreeSampler.descendants(of: 99, in: entries).isEmpty)
    }

    @Test
    func sumsTheTreeAndPicksTheLargestProcess() {
        var sampler = ProcessTreeSampler(root: 10)
        let tree = [Entry(pid: 10, parent: 1, name: "cmd.exe", threads: 1),
                    Entry(pid: 11, parent: 10, name: "dotnet.exe", threads: 20)]
        let first = sampler.record(tree: tree, counters: [
            10: .init(identity: 1, cpuSeconds: 0.1, residentBytes: 4_000_000),
            11: .init(identity: 2, cpuSeconds: 1.0, residentBytes: 90_000_000)
        ], at: 1_000_000_000)
        #expect(first.cpuPercent == nil)
        #expect(first.residentBytes == 94_000_000)
        #expect(first.threadCount == 21)
        #expect(first.processCount == 2)
        #expect(first.mainProcess == "dotnet.exe")

        // One second later dotnet used half a core; cmd did nothing.
        let second = sampler.record(tree: tree, counters: [
            10: .init(identity: 1, cpuSeconds: 0.1, residentBytes: 4_000_000),
            11: .init(identity: 2, cpuSeconds: 1.5, residentBytes: 95_000_000)
        ], at: 2_000_000_000)
        #expect(abs((second.cpuPercent ?? 0) - 50) < 0.01)
    }

    #if os(Windows)
    @Test
    func sampleFollowsChildProcesses() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "C:\\Windows\\System32\\cmd.exe")
        process.arguments = ["/d", "/c", "ping -n 4 127.0.0.1 > nul"]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        var sampler = ProcessTreeSampler(root: UInt32(process.processIdentifier))
        var sample = sampler.sample()
        // A busy computer takes a while to start the child.
        let deadline = Date(timeIntervalSinceNow: 2.5)
        while (sample?.processCount ?? 0) < 2, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            sample = sampler.sample()
        }
        let metrics = try #require(sample)
        #expect(metrics.processCount >= 2)
        #expect(metrics.residentBytes > 0)
    }
    #endif
}
