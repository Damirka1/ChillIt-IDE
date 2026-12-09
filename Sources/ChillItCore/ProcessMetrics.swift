import Foundation
#if os(macOS)
import Darwin
#elseif os(Windows)
import WinSDK
import WinSDK.PSAPI
import WinSDK.ToolHelp
#endif

/// Two samples are needed to calculate CPU usage. Memory is the resident working set.
public struct ProcessMetrics: Equatable, Sendable {
    public let cpuPercent: Double?
    public let residentBytes: UInt64?
    public let threadCount: Int?
}

public struct ProcessSampler: Sendable {
    struct Counters: Sendable {
        let identity: UInt64
        let cpuSeconds: Double
        let residentBytes: UInt64?
        let threadCount: Int?
    }

    private var previous: (time: UInt64, counters: Counters)?
    public let pid: UInt32

    public init(pid: UInt32) { self.pid = pid }

    /// Reads operating-system counters. Call from a background queue.
    public mutating func sample() -> ProcessMetrics? {
        record(Self.read(pid), at: DispatchTime.now().uptimeNanoseconds)
    }

    mutating func record(_ counters: Counters?, at timestamp: UInt64) -> ProcessMetrics? {
        let last = previous
        previous = counters.map { (timestamp, $0) }
        guard let counters else { return nil }
        var cpu: Double?
        if let last, last.counters.identity == counters.identity, timestamp > last.time,
           counters.cpuSeconds >= last.counters.cpuSeconds {
            let seconds = Double(timestamp - last.time) / 1_000_000_000
            cpu = 100 * (counters.cpuSeconds - last.counters.cpuSeconds) / seconds
        }
        return ProcessMetrics(cpuPercent: cpu, residentBytes: counters.residentBytes,
                              threadCount: counters.threadCount)
    }

    private static func read(_ pid: UInt32) -> Counters? {
        #if os(macOS)
        guard let identifier = Int32(exactly: pid) else { return nil }
        var usage = rusage_info_v2()
        let read = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(identifier, RUSAGE_INFO_V2, $0)
            }
        }
        guard read == 0 else { return nil }
        var task = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let threads = proc_pidinfo(identifier, PROC_PIDTASKINFO, 0, &task, size) == size
            ? Int(task.pti_threadnum) : nil
        return Counters(identity: usage.ri_proc_start_abstime,
                        cpuSeconds: (Double(usage.ri_user_time) + Double(usage.ri_system_time)) / 1_000_000_000,
                        residentBytes: usage.ri_resident_size, threadCount: threads)
        #elseif os(Windows)
        guard let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else { return nil }
        defer { CloseHandle(handle) }
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(handle, &created, &exited, &kernel, &user), ticks(exited) == 0 else { return nil }
        var memory = PROCESS_MEMORY_COUNTERS()
        memory.cb = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS>.size)
        let resident = K32GetProcessMemoryInfo(handle, &memory, memory.cb) ? UInt64(memory.WorkingSetSize) : nil
        return Counters(identity: ticks(created), cpuSeconds: (Double(ticks(kernel)) + Double(ticks(user))) / 10_000_000,
                        residentBytes: resident, threadCount: threadCount(pid))
        #else
        return nil
        #endif
    }

    #if os(Windows)
    private static func ticks(_ time: FILETIME) -> UInt64 {
        UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
    }

    private static func threadCount(_ pid: UInt32) -> Int? {
        let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPTHREAD), 0)
        guard snapshot != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(snapshot) }
        var thread = THREADENTRY32()
        thread.dwSize = DWORD(MemoryLayout<THREADENTRY32>.size)
        guard Thread32First(snapshot, &thread) else { return nil }
        var count = 0
        repeat {
            if thread.th32OwnerProcessID == pid { count += 1 }
            thread.dwSize = DWORD(MemoryLayout<THREADENTRY32>.size)
        } while Thread32Next(snapshot, &thread)
        return count
    }
    #endif
}
