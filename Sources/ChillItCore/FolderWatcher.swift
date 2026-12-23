import Foundation
import Synchronization
#if os(Windows)
import WinSDK
#elseif os(macOS)
import CoreServices
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#if os(Android)
import Android
#endif

/// Tells when files of a project change, whoever changes them. The system reports the changes, so
/// waiting costs nothing. Linux watches every folder on its own, so a very large project is not watched there.
public final class FolderWatcher: Sendable {
    public struct Change: Sendable, Equatable {
        /// Files or folders were added, removed or renamed; otherwise only contents changed.
        public var affectsList = false
    }

    /// Collects changes: a build or a checkout touches many files, and one call for all of them is enough.
    private final class Collector: Sendable {
        private struct State {
            var change: Change?
            var first = DispatchTime.now()
            var last = DispatchTime.now()
        }
        private static let quiet: DispatchTimeInterval = .milliseconds(700)
        /// Changes that never pause are still told about this often.
        private static let longest: DispatchTimeInterval = .seconds(10)

        private let ignored: Set<String>
        private let report: @Sendable (Change) -> Void
        private let queue = DispatchQueue(label: "ChillIt.FolderWatcher", qos: .utility)
        private let state = Mutex(State())
        private let isStopped = Atomic(false)

        init(ignoring ignored: Set<String>, report: @escaping @Sendable (Change) -> Void) {
            self.ignored = ignored
            self.report = report
        }

        func stop() { isStopped.store(true, ordering: .relaxed) }

        /// `path` is relative to the folder, with `/` between the names.
        func add(_ path: String, affectsList: Bool) {
            guard FolderWatcher.matters(path, ignoring: ignored) else { return }
            let now = DispatchTime.now()
            let isFirst = state.withLock { state -> Bool in
                let isFirst = state.change == nil
                if isFirst { state.first = now }
                state.last = now
                state.change = Change(affectsList: affectsList && !path.hasPrefix(".git/") || state.change?.affectsList == true)
                return isFirst
            }
            if isFirst { wait() }
        }

        private func wait() {
            queue.asyncAfter(deadline: state.withLock { min($0.last + Self.quiet, $0.first + Self.longest) }) { [self] in
                guard !isStopped.load(ordering: .relaxed) else { return }
                let due = state.withLock { state -> Change? in
                    guard DispatchTime.now() >= min(state.last + Self.quiet, state.first + Self.longest) else { return nil }
                    defer { state.change = nil }
                    return state.change
                }
                if let due { report(due) } else { wait() }
            }
        }
    }

    /// Whether a change can be seen in the IDE: not in the folders of tools, and of `.git` only what a
    /// commit, a checkout or `git add` changes.
    static func matters(_ path: String, ignoring ignored: Set<String>) -> Bool {
        let names = path.split(separator: "/").map(String.init)
        guard let first = names.first else { return true }
        if first == ".git" {
            guard names.count > 1, !path.hasSuffix(".lock") else { return false }
            return ["HEAD", "index", "refs", "packed-refs", "MERGE_HEAD", "CHERRY_PICK_HEAD"].contains(names[1])
        }
        return !names.contains(where: ignored.contains)
    }

    private let collector: Collector

    #if os(Windows)
    private struct Handles: @unchecked Sendable {
        let folder: HANDLE
        let ready: HANDLE
        let stop: HANDLE
    }
    private let handles: Handles

    public init?(_ folder: URL, ignoring ignored: Set<String>, onChange: @escaping @Sendable (Change) -> Void) {
        let path = WorkspacePaths.display(folder).replacingOccurrences(of: "/", with: "\\")
        let directory = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_LIST_DIRECTORY), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                        DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS) | DWORD(FILE_FLAG_OVERLAPPED), nil)
        }
        guard let directory, directory != INVALID_HANDLE_VALUE else { return nil }
        guard let ready = CreateEventW(nil, true, false, nil) else {
            CloseHandle(directory)
            return nil
        }
        guard let stop = CreateEventW(nil, true, false, nil) else {
            CloseHandle(ready)
            CloseHandle(directory)
            return nil
        }
        handles = Handles(folder: directory, ready: ready, stop: stop)
        collector = Collector(ignoring: ignored, report: onChange)
        let thread = Thread { [handles, collector] in Self.watch(handles, collector) }
        thread.name = "ChillIt folder watcher"
        thread.start()
    }

    deinit {
        collector.stop()
        SetEvent(handles.stop)
    }

    /// Runs until `stop` is set or the folder is gone, then closes the handles.
    private static func watch(_ handles: Handles, _ collector: Collector) {
        let size = 64 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        let overlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
        defer {
            for handle in [handles.folder, handles.ready, handles.stop] { CloseHandle(handle) }
            overlapped.deallocate()
            buffer.deallocate()
        }
        let filter = DWORD(FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME | FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_SIZE)
        while true {
            overlapped.initialize(to: OVERLAPPED())
            overlapped.pointee.hEvent = handles.ready
            ResetEvent(handles.ready)
            guard ReadDirectoryChangesW(handles.folder, buffer, DWORD(size), true, filter, nil, overlapped, nil) else { return }
            var waited: [HANDLE?] = [handles.stop, handles.ready]
            let result = WaitForMultipleObjects(2, &waited, false, INFINITE)
            var count: DWORD = 0
            guard result == WAIT_OBJECT_0 + 1 else {
                // The system still owns the buffer until the cancelled read is over.
                CancelIoEx(handles.folder, overlapped)
                GetOverlappedResult(handles.folder, overlapped, &count, true)
                return
            }
            guard GetOverlappedResult(handles.folder, overlapped, &count, false) else { return }
            // Too many changes for the buffer: anything may be different.
            guard count > 0 else { collector.add("", affectsList: true); continue }
            var offset = 0
            while true {
                // FILE_NOTIFY_INFORMATION: next offset, action, length of the name in bytes, the name.
                let next = buffer.load(fromByteOffset: offset, as: DWORD.self)
                let action = buffer.load(fromByteOffset: offset + 4, as: DWORD.self)
                let length = Int(buffer.load(fromByteOffset: offset + 8, as: DWORD.self))
                let name = UnsafeRawBufferPointer(start: buffer + offset + 12, count: length).bindMemory(to: UInt16.self)
                collector.add(String(decoding: name, as: UTF16.self).replacingOccurrences(of: "\\", with: "/"),
                              affectsList: action != DWORD(FILE_ACTION_MODIFIED))
                if next == 0 { break }
                offset += Int(next)
            }
        }
    }
    #elseif os(macOS)
    /// What the callback of the event stream needs.
    private final class Target: Sendable {
        let collector: Collector
        let root: String
        init(_ collector: Collector, root: String) {
            self.collector = collector
            self.root = root
        }
    }
    private struct Stream: @unchecked Sendable { let reference: FSEventStreamRef }
    private let target: Target
    private let stream: Stream
    private let queue = DispatchQueue(label: "ChillIt.FolderWatcher.events", qos: .utility)

    public init?(_ folder: URL, ignoring ignored: Set<String>, onChange: @escaping @Sendable (Change) -> Void) {
        collector = Collector(ignoring: ignored, report: onChange)
        // Events carry the real path: `/private/var` for `/var`.
        guard let real = realpath(folder.path(percentEncoded: false), nil) else { return nil }
        let root = String(cString: real)
        free(real)
        target = Target(collector, root: root.hasSuffix("/") ? root : root + "/")
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(target).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let target = Unmanaged<Target>.fromOpaque(info).takeUnretainedValue()
            let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            let listFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagMustScanSubDirs)
            for index in 0..<count {
                let path = String(cString: names[index])
                target.collector.add(path.hasPrefix(target.root) ? String(path.dropFirst(target.root.count)) : "",
                                     affectsList: flags[index] & listFlags != 0)
            }
        }
        guard let reference = FSEventStreamCreate(nil, callback, &context, [root] as CFArray,
                                                  FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                                  FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents)) else { return nil }
        stream = Stream(reference: reference)
        FSEventStreamSetDispatchQueue(reference, queue)
        FSEventStreamStart(reference)
    }

    deinit {
        collector.stop()
        FSEventStreamStop(stream.reference)
        FSEventStreamInvalidate(stream.reference)
        FSEventStreamRelease(stream.reference)
        // A callback that already runs still uses the target.
        queue.sync {}
    }
    #else
    /// inotify knows single folders: each one gets a watch, new ones as they appear.
    private final class Tree: @unchecked Sendable {
        private static let mask = UInt32(IN_CREATE) | UInt32(IN_DELETE) | UInt32(IN_MOVED_FROM) | UInt32(IN_MOVED_TO) | UInt32(IN_CLOSE_WRITE)
            | UInt32(IN_MODIFY) | UInt32(IN_ONLYDIR) | UInt32(IN_DONT_FOLLOW)
        /// The system allows a user 8192 watches at least, usually many more, for all programs together.
        private static let limit = 20_000

        let descriptor: Int32
        /// Written to end the thread that reads.
        let stop: (read: Int32, write: Int32)
        private let root: String
        private let ignored: Set<String>
        private let collector: Collector
        /// Only the reading thread uses this after the start.
        private var folders: [Int32: String] = [:]

        init?(_ root: String, ignoring ignored: Set<String>, _ collector: Collector) {
            let descriptor = inotify_init1(Int32(IN_NONBLOCK) | Int32(IN_CLOEXEC))
            guard descriptor >= 0 else { return nil }
            var ends: [Int32] = [-1, -1]
            guard pipe(&ends) == 0 else { close(descriptor); return nil }
            for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
            self.descriptor = descriptor
            stop = (ends[0], ends[1])
            self.root = root
            self.ignored = ignored
            self.collector = collector
        }

        private func closeAll() {
            close(descriptor)
            close(stop.read)
            close(stop.write)
        }

        /// Of `.git` only what `matters` is about: objects have hundreds of folders.
        private func isWatched(_ path: String) -> Bool {
            path.isEmpty || path == ".git" || FolderWatcher.matters(path, ignoring: ignored)
        }

        /// `path` with everything under it; false when the system allows no more watches.
        private func watch(_ path: String) -> Bool {
            var waiting = [path]
            while let next = waiting.popLast() {
                guard isWatched(next) else { continue }
                let full = next.isEmpty ? root : root + "/" + next
                // Named before its contents are read: what appears in between is told about.
                let id = inotify_add_watch(descriptor, full, Self.mask)
                if id < 0 {
                    if errno == ENOSPC || errno == ENOMEM { return false }
                    continue
                }
                folders[id] = next
                if folders.count > Self.limit { return false }
                guard let directory = opendir(full) else { continue }
                defer { closedir(directory) }
                while let entry = readdir(directory) {
                    let name = withUnsafePointer(to: &entry.pointee.d_name) {
                        $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) { String(cString: $0) }
                    }
                    guard name != ".", name != ".." else { continue }
                    let child = next.isEmpty ? name : next + "/" + name
                    var isFolder = entry.pointee.d_type == UInt8(DT_DIR)
                    if entry.pointee.d_type == UInt8(DT_UNKNOWN) {
                        // Some file systems do not say.
                        var info = stat()
                        isFolder = lstat(root + "/" + child, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
                    }
                    if isFolder { waiting.append(child) }
                }
            }
            return true
        }

        func run() {
            let size = 64 * 1024
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<inotify_event>.alignment)
            defer { buffer.deallocate(); closeAll() }
            // With no watches left for all folders, some are better than none: the window looks again when it gets the focus.
            _ = watch("")
            while true {
                var waits = [pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0), pollfd(fd: stop.read, events: Int16(POLLIN), revents: 0)]
                if poll(&waits, 2, -1) < 0 {
                    if errno == EINTR { continue }
                    return
                }
                if waits[1].revents != 0 { return }
                let count = read(descriptor, buffer, size)
                if count <= 0 {
                    if count < 0, errno == EAGAIN || errno == EINTR { continue }
                    return
                }
                var offset = 0
                while offset + MemoryLayout<inotify_event>.size <= count {
                    let event = buffer.load(fromByteOffset: offset, as: inotify_event.self)
                    let name = event.len > 0 ? String(cString: (buffer + offset + MemoryLayout<inotify_event>.size).assumingMemoryBound(to: CChar.self)) : ""
                    offset += MemoryLayout<inotify_event>.size + Int(event.len)
                    take(event, name)
                }
            }
        }

        private func take(_ event: inotify_event, _ name: String) {
            // Too much at once: some of it was lost.
            if event.mask & UInt32(IN_Q_OVERFLOW) != 0 { return collector.add("", affectsList: true) }
            if event.mask & UInt32(IN_IGNORED) != 0 { folders[event.wd] = nil; return }
            guard let folder = folders[event.wd], !name.isEmpty else { return }
            let path = folder.isEmpty ? name : folder + "/" + name
            let isListed = event.mask & (UInt32(IN_CREATE) | UInt32(IN_DELETE) | UInt32(IN_MOVED_FROM) | UInt32(IN_MOVED_TO)) != 0
            if event.mask & UInt32(IN_ISDIR) != 0 {
                if event.mask & UInt32(IN_MOVED_FROM) != 0 {
                    // The watches go with the folder: forget its old names, a new place inside the project is watched anew.
                    for (id, old) in folders where old == path || old.hasPrefix(path + "/") {
                        inotify_rm_watch(descriptor, numericCast(id))
                        folders[id] = nil
                    }
                } else if event.mask & (UInt32(IN_CREATE) | UInt32(IN_MOVED_TO)) != 0 {
                    _ = watch(path)
                }
            }
            collector.add(path, affectsList: isListed)
        }
    }

    private let stopEnd: Int32

    public init?(_ folder: URL, ignoring ignored: Set<String>, onChange: @escaping @Sendable (Change) -> Void) {
        collector = Collector(ignoring: ignored, report: onChange)
        guard let real = realpath(folder.path(percentEncoded: false), nil) else { return nil }
        let root = String(cString: real)
        free(real)
        guard let tree = Tree(root == "/" ? "" : root, ignoring: ignored, collector) else { return nil }
        stopEnd = tree.stop.write
        let thread = Thread { tree.run() }
        thread.name = "ChillIt.FolderWatcher"
        thread.start()
    }

    deinit {
        collector.stop()
        var end: UInt8 = 0
        _ = write(stopEnd, &end, 1)
    }
    #endif
}
