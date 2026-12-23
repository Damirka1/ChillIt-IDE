import Foundation
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#elseif os(Windows)
import WinSDK
import WinSDK.PSAPI
import WinSDK.ToolHelp
#endif

/// Resource use of a process and all of its descendants: a launched program usually runs
/// below a shell or a launcher (`cmd /c dotnet run` → `dotnet run` → `dotnet App.dll`).
public struct ProcessTreeMetrics: Equatable, Sendable {
    /// Sum over the tree; nil on the first sample (CPU needs two).
    public let cpuPercent: Double?
    public let residentBytes: UInt64
    public let threadCount: Int
    public let processCount: Int
    /// Executable name of the process using the most memory, e.g. "dotnet.exe".
    public let mainProcess: String?
}

/// A process and everything it started, as they were when this value was made.
struct ProcessTree: Sendable {
    /// The root first, so that it does not start replacements. `identity` tells a process from a
    /// later one with the same number.
    let members: [(pid: UInt32, identity: UInt64)]

    init(root: UInt32) {
        var members: [(pid: UInt32, identity: UInt64)] = []
        var known: [UInt32: UInt64] = [:]
        for entry in ProcessTreeSampler.descendants(of: root, in: ProcessTreeSampler.processes()) {
            guard let identity = ProcessTreeSampler.counters(entry.pid)?.identity else { continue }
            // Windows keeps the number of a parent that ended: a process older than its "parent" is someone else's.
            if entry.pid != root {
                guard let parent = known[entry.parent], parent <= identity else { continue }
            }
            known[entry.pid] = identity
            members.append((entry.pid, identity))
        }
        self.members = members
    }

    /// Asks the processes to end; with `force`, and always on Windows, they get no say in it.
    func terminate(force: Bool = false) {
        for (pid, identity) in members where ProcessTreeSampler.counters(pid)?.identity == identity {
            #if os(Windows)
            guard let handle = OpenProcess(DWORD(PROCESS_TERMINATE), false, DWORD(pid)) else { continue }
            TerminateProcess(handle, 1)
            CloseHandle(handle)
            #else
            _ = kill(pid_t(pid), force ? SIGKILL : SIGTERM)
            #endif
        }
    }
}

public struct ProcessTreeSampler: Sendable {
    struct Entry: Sendable, Equatable {
        let pid: UInt32
        let parent: UInt32
        let name: String
        let threads: Int
    }

    struct Counters: Sendable, Equatable {
        let identity: UInt64
        let cpuSeconds: Double
        let residentBytes: UInt64
    }

    public let root: UInt32
    private var previous: (time: UInt64, counters: [UInt32: Counters])?

    public init(root: UInt32) { self.root = root }

    /// Reads operating-system counters for the tree. Call from a background queue.
    /// Returns nil once the root process has exited.
    public mutating func sample() -> ProcessTreeMetrics? {
        let entries = Self.processes()
        let tree = Self.descendants(of: root, in: entries)
        var counters: [UInt32: Counters] = [:]
        for entry in tree {
            if let value = Self.counters(entry.pid) { counters[entry.pid] = value }
        }
        guard counters[root] != nil else {
            previous = nil
            return nil
        }
        return record(tree: tree, counters: counters, at: DispatchTime.now().uptimeNanoseconds)
    }

    mutating func record(tree: [Entry], counters: [UInt32: Counters], at timestamp: UInt64) -> ProcessTreeMetrics {
        var cpu: Double?
        if let last = previous, timestamp > last.time {
            let seconds = Double(timestamp - last.time) / 1_000_000_000
            var busy = 0.0
            for (pid, now) in counters {
                // A process seen for the first time counts from its start; a reused PID is a new process.
                if let before = last.counters[pid], before.identity == now.identity {
                    busy += max(0, now.cpuSeconds - before.cpuSeconds)
                }
            }
            cpu = 100 * busy / seconds
        }
        previous = (timestamp, counters)
        let live = tree.filter { counters[$0.pid] != nil }
        let main = live.max { (counters[$0.pid]?.residentBytes ?? 0) < (counters[$1.pid]?.residentBytes ?? 0) }
        return ProcessTreeMetrics(cpuPercent: cpu,
                                  residentBytes: counters.values.reduce(0) { $0 + $1.residentBytes },
                                  threadCount: live.reduce(0) { $0 + $1.threads },
                                  processCount: live.count,
                                  mainProcess: main?.name)
    }

    /// `root` and every process below it. Pure, unit tested.
    static func descendants(of root: UInt32, in entries: [Entry]) -> [Entry] {
        var children: [UInt32: [Entry]] = [:]
        for entry in entries where entry.pid != entry.parent { children[entry.parent, default: []].append(entry) }
        guard let start = entries.first(where: { $0.pid == root }) else { return [] }
        var result: [Entry] = []
        var queue = [start]
        var seen: Set<UInt32> = []
        while let next = queue.popLast() {
            guard seen.insert(next.pid).inserted else { continue }
            result.append(next)
            queue += children[next.pid] ?? []
        }
        return result
    }

    static func processes() -> [Entry] {
        #if os(Windows)
        let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
        guard snapshot != INVALID_HANDLE_VALUE else { return [] }
        defer { CloseHandle(snapshot) }
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        guard Process32FirstW(snapshot, &entry) else { return [] }
        var result: [Entry] = []
        repeat {
            let name = withUnsafeBytes(of: entry.szExeFile) { raw -> String in
                let units = raw.bindMemory(to: UInt16.self)
                let length = units.firstIndex(of: 0) ?? units.count
                return String(decoding: units[..<length], as: UTF16.self)
            }
            result.append(Entry(pid: entry.th32ProcessID, parent: entry.th32ParentProcessID, name: name,
                                threads: Int(entry.cntThreads)))
            entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        } while Process32NextW(snapshot, &entry)
        return result
        #elseif os(macOS)
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return [] }
        return pids.prefix(Int(filled)).compactMap { pid -> Entry? in
            guard pid > 0 else { return nil }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            var task = proc_taskinfo()
            let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
            let threads = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize ? Int(task.pti_threadnum) : 0
            let name = withUnsafeBytes(of: info.pbi_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            return Entry(pid: UInt32(pid), parent: info.pbi_ppid, name: name, threads: threads)
        }
        #elseif os(Linux)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { return [] }
        return entries.compactMap { name -> Entry? in
            guard let pid = UInt32(name),
                  let stat = try? String(contentsOfFile: "/proc/\(name)/stat", encoding: .utf8),
                  let open = stat.firstIndex(of: "("),
                  let close = stat.lastIndex(of: ")") else { return nil }
            let comm = String(stat[stat.index(after: open)..<close])
            let rest = stat[stat.index(after: close)...].split(separator: " ")
            // After ") ": [0]=state, [1]=ppid, ..., [17]=num_threads
            guard rest.count > 17, let ppid = UInt32(rest[1]) else { return nil }
            let threads = Int(rest[17]) ?? 0
            return Entry(pid: pid, parent: ppid, name: comm, threads: threads)
        }
        #else
        return []
        #endif
    }

    static func counters(_ pid: UInt32) -> Counters? {
        #if os(Windows)
        guard let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else { return nil }
        defer { CloseHandle(handle) }
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(handle, &created, &exited, &kernel, &user), ticks(exited) == 0 else { return nil }
        var memory = PROCESS_MEMORY_COUNTERS()
        memory.cb = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS>.size)
        let resident = K32GetProcessMemoryInfo(handle, &memory, memory.cb) ? UInt64(memory.WorkingSetSize) : 0
        return Counters(identity: ticks(created), cpuSeconds: (Double(ticks(kernel)) + Double(ticks(user))) / 10_000_000,
                        residentBytes: resident)
        #elseif os(macOS)
        guard let identifier = Int32(exactly: pid) else { return nil }
        var usage = rusage_info_v2()
        let read = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(identifier, RUSAGE_INFO_V2, $0)
            }
        }
        guard read == 0 else { return nil }
        return Counters(identity: usage.ri_proc_start_abstime,
                        cpuSeconds: (Double(usage.ri_user_time) + Double(usage.ri_system_time)) / 1_000_000_000,
                        residentBytes: usage.ri_resident_size)
        #elseif os(Linux)
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let close = stat.lastIndex(of: ")") else { return nil }
        let rest = stat[stat.index(after: close)...].split(separator: " ")
        // After ") ": [11]=utime, [12]=stime, [19]=starttime, [21]=rss (in pages)
        // A process that ended stays listed as a zombie until its parent asks for the exit code; in a container perhaps forever.
        guard rest.count > 21, rest[0] != "Z", rest[0] != "X",
              let utime = Double(rest[11]),
              let stime = Double(rest[12]),
              let starttime = UInt64(rest[19]),
              let rssPages = UInt64(rest[21]) else { return nil }
        let ticksPerSecond = Double(max(1, sysconf(Int32(_SC_CLK_TCK))))
        let pageSize = UInt64(max(4096, sysconf(Int32(_SC_PAGESIZE))))
        return Counters(
            identity: starttime,
            cpuSeconds: (utime + stime) / ticksPerSecond,
            residentBytes: rssPages * pageSize
        )
        #else
        return nil
        #endif
    }

    #if os(Windows)
    private static func ticks(_ time: FILETIME) -> UInt64 {
        UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
    }
    #endif
}
