import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#endif

/// Timing helpers for the built-in benchmark mode.
public enum Benchmark {
    /// Milliseconds since the operating system started this process, or nil where unknown.
    public static func millisecondsSinceProcessStart() -> Double? {
        #if os(macOS)
        var usage = rusage_info_v2()
        let read = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0)
            }
        }
        guard read == 0 else { return nil }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let elapsed = mach_absolute_time() - usage.ri_proc_start_abstime
        return Double(elapsed) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000
        #elseif os(Windows)
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME(), now = FILETIME()
        guard GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user) else { return nil }
        GetSystemTimeAsFileTime(&now)
        func ticks(_ time: FILETIME) -> UInt64 { UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime) }
        guard ticks(now) >= ticks(created) else { return nil }
        return Double(ticks(now) - ticks(created)) / 10_000
        #else
        return nil
        #endif
    }

    /// Monotonic milliseconds for measuring intervals inside the process.
    public static func now() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000
    }

    /// Nearest-rank percentile (`p` in 0...100); nil for no samples.
    public static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((min(max(p, 0), 100) / 100 * Double(sorted.count)).rounded(.up))
        return sorted[max(0, min(sorted.count - 1, rank - 1))]
    }

    /// One measured scenario, written as a JSON line by the app and read by the benchmark script.
    public struct Sample: Codable, Equatable, Sendable {
        public let scenario: String
        public let milliseconds: [Double]

        public init(scenario: String, milliseconds: [Double]) {
            self.scenario = scenario
            self.milliseconds = milliseconds
        }

        public func jsonLine() -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        }
    }
}
