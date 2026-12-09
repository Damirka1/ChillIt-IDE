@testable import ChillItCore
import Foundation
import Testing

struct ProcessMetricsTests {
    @Test
    func calculatesCPUFromDeltasAndResetsForReusedPID() {
        var sampler = ProcessSampler(pid: 42)
        func counters(_ id: UInt64, _ cpu: Double) -> ProcessSampler.Counters {
            ProcessSampler.Counters(identity: id, cpuSeconds: cpu, residentBytes: 1024, threadCount: 4)
        }
        let first = sampler.record(counters(1, 2), at: 1_000_000_000)
        #expect(first?.cpuPercent == nil)
        #expect(first?.residentBytes == 1024)
        #expect(first?.threadCount == 4)
        #expect(sampler.record(counters(1, 3.5), at: 2_000_000_000)?.cpuPercent == 150)
        #expect(sampler.record(counters(2, 1), at: 3_000_000_000)?.cpuPercent == nil)
        #expect(sampler.record(nil, at: 4_000_000_000) == nil)
        #expect(sampler.record(counters(2, 2), at: 5_000_000_000)?.cpuPercent == nil)
    }

    #if os(macOS) || os(Windows)
    @Test
    func readsResidentMemoryAndThreadsOfCurrentProcess() throws {
        var sampler = ProcessSampler(pid: UInt32(bitPattern: ProcessInfo.processInfo.processIdentifier))
        let sample = sampler.sample()
        let first = try #require(sample)
        #expect((first.residentBytes ?? 0) > 0)
        #expect((first.threadCount ?? 0) > 0)
        #expect(sampler.sample()?.cpuPercent != nil)
    }
    #endif
}
