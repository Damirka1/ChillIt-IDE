import Foundation
import Synchronization

/// One line of a device's log.
public struct AndroidLogLine: Sendable, Equatable {
    public enum Level: Int, Sendable, Comparable, CaseIterable {
        case verbose, debug, info, warning, error, fatal

        public var letter: String { ["V", "D", "I", "W", "E", "F"][rawValue] }
        public var title: String { Localization.text(["Verbose", "Debug", "Info", "Warning", "Error", "Fatal"][rawValue]) }
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

        init?(letter: UInt8) {
            guard let index = Array("VDIWEF".utf8).firstIndex(of: letter) else { return nil }
            self.init(rawValue: index)
        }
    }

    /// As the device wrote it: `12-16 01:17:36.905`.
    public let time: String
    /// The Android user of the app that wrote the line; every app has its own.
    public let uid: Int
    public let pid: Int
    public let tid: Int
    public let level: Level
    public let tag: String
    public let message: String

    /// Parses `12-16 01:17:36.905 10207  1633  6861 I Tag: text`, the form `logcat -v threadtime -v uid` prints.
    public init?(_ bytes: some Collection<UInt8>) {
        let line = Array(bytes)
        var at = 0
        func field() -> ArraySlice<UInt8>? {
            while at < line.count, line[at] == 0x20 { at += 1 }
            let start = at
            while at < line.count, line[at] != 0x20 { at += 1 }
            return at > start ? line[start..<at] : nil
        }
        guard let first = line.first, (0x30...0x39).contains(first), let date = field(), let clock = field(), let user = field(),
              let uid = Self.uid(user), let pid = field().flatMap(Self.number), let tid = field().flatMap(Self.number),
              let letter = field(), letter.count == 1, let level = Level(letter: letter.first!) else { return nil }
        time = String(decoding: date, as: UTF8.self) + " " + String(decoding: clock, as: UTF8.self)
        (self.uid, self.pid, self.tid, self.level) = (uid, pid, tid, level)
        if at < line.count { at += 1 }
        var split = at
        while split < line.count, !(line[split] == 0x3A && (split + 1 == line.count || line[split + 1] == 0x20)) { split += 1 }
        var tagEnd = split
        while tagEnd > at, line[tagEnd - 1] == 0x20 { tagEnd -= 1 }
        tag = String(decoding: line[at..<tagEnd], as: UTF8.self)
        var end = line.count
        if end > 0, line[end - 1] == 0x0D { end -= 1 }
        message = split + 2 < end ? String(decoding: line[(split + 2)..<end], as: UTF8.self) : ""
    }

    private static func number(_ digits: ArraySlice<UInt8>) -> Int? {
        var value = 0
        for digit in digits {
            guard (0x30...0x39).contains(digit), value < 1 << 40 else { return nil }
            value = value * 10 + Int(digit - 0x30)
        }
        return value
    }

    /// A number, or the name older devices print: `u0_a52` is user 0, app 52.
    private static func uid(_ field: ArraySlice<UInt8>) -> Int? {
        if let value = number(field) { return value }
        let name = String(decoding: field, as: UTF8.self)
        if let match = name.wholeMatch(of: /u(\d+)_a(\d+)/), let user = Int(match.1), let app = Int(match.2) { return user * 100_000 + 10_000 + app }
        return ["root": 0, "system": 1000, "radio": 1001, "bluetooth": 1002, "shell": 2000][name] ?? -1
    }

    /// The line as it is copied.
    public var text: String { "\(time) \(pid)-\(tid) \(level.letter) \(tag): \(message)" }
}

/// Which lines are shown.
public struct AndroidLogFilter: Sendable, Equatable {
    /// Only lines of this app; nil shows every app and Android itself.
    public var package: String?
    public var level: AndroidLogLine.Level = .verbose
    /// Words to find in the tag or the text, in this order and next to each other; case does not
    /// matter. `tag:Name` looks in the tag, `-word` hides lines.
    public var search = ""

    public init(package: String? = nil, level: AndroidLogLine.Level = .verbose, search: String = "") {
        self.package = package
        self.level = level
        self.search = search
    }

    /// `search` taken apart.
    public struct Query: Sendable, Equatable {
        public var phrase = ""
        public var tags: [String] = []
        public var hidden: [String] = []

        public init(_ search: String) {
            var words: [Substring] = []
            for word in search.split(separator: " ") {
                if word.lowercased().hasPrefix("tag:") {
                    if word.count > 4 { tags.append(word.dropFirst(4).lowercased()) }
                } else if word.hasPrefix("-"), word.count > 1 {
                    hidden.append(word.dropFirst().lowercased())
                } else if word != "-" {
                    words.append(word)
                }
            }
            phrase = words.joined(separator: " ").lowercased()
        }

        func matches(_ line: AndroidLogLine) -> Bool {
            if !tags.isEmpty, !tags.contains(where: { TextScan.contains($0, in: line.tag) }) { return false }
            if hidden.contains(where: { TextScan.contains($0, in: line.message) || TextScan.contains($0, in: line.tag) }) { return false }
            return phrase.isEmpty || TextScan.contains(phrase, in: line.message) || TextScan.contains(phrase, in: line.tag)
        }
    }
}

/// Case-insensitive search that is quick enough for a hundred thousand lines.
public enum TextScan {
    /// `needle` must be lowercased.
    static func contains(_ needle: String, in text: String) -> Bool { first(needle, in: text) != nil }

    /// Offset of `needle`, which must be lowercased, in the bytes of `text`. Letters outside of
    /// ASCII go the slow way, where the answer is 0 for a match.
    static func first(_ needle: String, in text: String) -> Int? {
        guard !needle.isEmpty else { return 0 }
        guard needle.utf8.allSatisfy({ $0 < 0x80 }) else { return text.lowercased().contains(needle) ? 0 : nil }
        var needle = needle, text = text
        return needle.withUTF8 { needle in
            text.withUTF8 { text in
                guard text.count >= needle.count else { return nil }
                let head = needle[0]
                for start in 0...(text.count - needle.count) where lower(text[start]) == head {
                    var at = 1
                    while at < needle.count, lower(text[start + at]) == needle[at] { at += 1 }
                    if at == needle.count { return start }
                }
                return nil
            }
        }
    }

    @inline(__always) private static func lower(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte }
}

/// The lines of a device that were read so far. Lines of other apps are dropped first, so a chatty
/// system does not push out what the app wrote.
struct AndroidLogStore {
    private(set) var lines: [AndroidLogLine] = []
    let limit: Int

    init(limit: Int) { self.limit = limit }

    /// `uid` is the app that matters, if one is chosen.
    mutating func append(_ new: [AndroidLogLine], keeping uid: Int?) {
        lines += new
        guard lines.count > limit + limit / 5 else { return }
        var excess = lines.count - limit
        if let uid {
            lines.removeAll { line in
                guard excess > 0, line.uid != uid else { return false }
                excess -= 1
                return true
            }
        }
        if excess > 0 { lines.removeFirst(excess) }
    }

    mutating func clear() { lines = [] }
}

/// Reads a device's log and hands out the lines that pass a filter.
///
/// Everything runs on its own queue; `take()` is for the main thread after `wake` was called.
public final class AndroidLog: Sendable {
    /// What changed since the last `take()`.
    public struct Update: Sendable {
        /// The lines replace those taken before, rather than follow them.
        public var isFresh = false
        public var lines: [AndroidLogLine] = []
        /// The device is gone, or adb failed.
        public var failure: String?
        /// The chosen app is not on the device (yet).
        public var isAppMissing = false
    }

    public static let limit = 100_000

    private struct State {
        var process: Process?
        var serial: String?
        var stopped = false
        var paused = false
        var store = AndroidLogStore(limit: AndroidLog.limit)
        var filter: AndroidLogFilter
        var query: AndroidLogFilter.Query
        /// The Android user of the chosen app.
        var uid: Int?
        var isAppMissing = false
        /// Answers of older lookups are ignored.
        var lookup = 0
        var rest: [UInt8] = []
    }

    private let sdk: AndroidSDK
    private let deviceID: String
    private let wake: @Sendable () -> Void
    private let queue = DispatchQueue(label: "ChillItCore.androidLog")
    /// Touched on `queue` only.
    private nonisolated(unsafe) var state: State
    /// nil when there is nothing new.
    private let outbox = Mutex<Update?>(nil)
    private let process = Mutex<(running: Process?, stopped: Bool)>((nil, false))

    public init(sdk: AndroidSDK, deviceID: String, filter: AndroidLogFilter, wake: @escaping @Sendable () -> Void) {
        self.sdk = sdk
        self.deviceID = deviceID
        self.wake = wake
        state = State(filter: filter, query: .init(filter.search))
    }

    public func start() {
        let thread = Thread { [self] in read() }
        thread.name = "ChillIt Logcat"
        thread.start()
    }

    public func stop() {
        let running = process.withLock { state -> Process? in
            state.stopped = true
            defer { state.running = nil }
            return state.running
        }
        if let running, running.isRunning { running.terminate() }
        queue.async { [self] in state.stopped = true }
    }

    public func setFilter(_ filter: AndroidLogFilter) {
        queue.async { [self] in
            guard filter != state.filter else { return }
            let sameApp = filter.package == state.filter.package
            state.filter = filter
            state.query = .init(filter.search)
            if !sameApp {
                state.uid = nil
                state.isAppMissing = false
                state.lookup += 1
                findApp()
            }
            refill()
        }
    }

    /// The chosen app was installed or started: a new installation has another Android user.
    public func appChanged() { queue.async { [self] in findApp() } }

    /// Lines are still collected but nobody is woken.
    public func setPaused(_ paused: Bool) {
        queue.async { [self] in
            guard paused != state.paused else { return }
            state.paused = paused
            if paused { return }
            if state.filter.package != nil, state.uid == nil { findApp() }
            refill()
        }
    }

    public func clear() {
        queue.async { [self] in
            state.store.clear()
            refill()
        }
    }

    public func take() -> Update? { outbox.withLock { box in defer { box = nil }; return box } }

    /// Apps that did not come with Android.
    public static func installedApps(sdk: AndroidSDK, deviceID: String) -> [String] {
        guard let serial = AndroidDevice.connected(sdk: sdk).first(where: { $0.id == deviceID })?.serial,
              let output = try? ProcessRunner.run(sdk.adb.path, ["-s", serial, "shell", "pm list packages -3"]).stdoutText else { return [] }
        return output.split(whereSeparator: \.isNewline).compactMap { $0.hasPrefix("package:") ? String($0.dropFirst(8)) : nil }.sorted()
    }

    // MARK: - Reading

    private func read() {
        guard let device = AndroidDevice.connected(sdk: sdk).first(where: { $0.id == deviceID }), device.state == .ready, let serial = device.serial else {
            fail(L("The device is not connected."))
            return
        }
        queue.sync {
            state.serial = serial
            findApp()
        }
        let process = Process()
        process.executableURL = sdk.adb
        process.arguments = ["-s", serial, "logcat", "-v", "threadtime", "-v", "uid"]
        let launched: FileIOGate.LaunchedPipes?
        do {
            launched = try self.process.withLock { state in
                guard !state.stopped else { return nil }
                let pipes = try FileIOGate.launch(process, input: false, captureError: false)
                state.running = process
                return pipes
            }
        } catch {
            fail(error.localizedDescription)
            return
        }
        guard let launched else { return }
        let reader = PipeReader(launched.output.fileHandleForReading) { process.isRunning }
        while let bytes = reader.next() { queue.sync { take(bytes) } }
        fail(L("The device was disconnected."))
    }

    private func fail(_ text: String) {
        guard process.withLock({ !$0.stopped }) else { return }
        post { $0.failure = text }
    }

    private func take(_ bytes: Data) {
        state.rest += bytes
        guard let end = state.rest.lastIndex(of: 0x0A) else { return }
        let lines = state.rest[..<end].split(separator: 0x0A).compactMap { AndroidLogLine($0) }
        state.rest.removeSubrange(...end)
        guard !lines.isEmpty else { return }
        state.store.append(lines, keeping: state.uid)
        guard !state.paused else { return }
        let shown = lines.filter(passes)
        if !shown.isEmpty { post { $0.lines += shown } }
    }

    private func passes(_ line: AndroidLogLine) -> Bool {
        if state.filter.package != nil, line.uid != state.uid { return false }
        return line.level >= state.filter.level && state.query.matches(line)
    }

    /// Sends everything that passes the filter again.
    private func refill() {
        guard !state.paused else { return }
        let lines = state.store.lines.filter(passes), missing = state.isAppMissing
        post {
            $0.isFresh = true
            $0.lines = lines
            $0.isAppMissing = missing
        }
    }

    /// A burst of lines wakes the window once.
    private func post(_ change: (inout Update) -> Void) {
        let isFirst = outbox.withLock { box in
            let isFirst = box == nil
            var update = box ?? Update()
            change(&update)
            box = update
            return isFirst
        }
        if isFirst { queue.asyncAfter(deadline: .now() + 0.05) { [wake] in wake() } }
    }

    /// Looks up the chosen app's Android user, again every few seconds until the app is installed.
    private func findApp() {
        guard let package = state.filter.package, let serial = state.serial, !state.stopped, !state.paused else { return }
        state.lookup += 1
        let adb = sdk.adb.path, lookup = state.lookup
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let name = AndroidInput.quoted(package)
            let command = "pm list packages -U \(name); dumpsys package \(name) | grep -m1 -E 'userId=|appId='"
            let output = (try? ProcessRunner.run(adb, ["-s", serial, "shell", command]))?.stdoutText ?? ""
            let uid = Self.uid(of: package, in: output)
            queue.async { [self] in
                guard state.lookup == lookup, !state.stopped else { return }
                if uid != state.uid || state.isAppMissing != (uid == nil) {
                    state.uid = uid
                    state.isAppMissing = uid == nil
                    refill()
                }
                guard uid == nil else { return }
                queue.asyncAfter(deadline: .now() + 3) { [self] in if state.lookup == lookup { findApp() } }
            }
        }
    }

    static func uid(of package: String, in output: String) -> Int? {
        for line in output.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if let match = line.wholeMatch(of: /package:(\S+) uid:(\d+).*/), match.1 == package { return Int(match.2) }
            if let match = line.firstMatch(of: /\b(?:userId|appId)=(\d+)/) { return Int(match.1) }
        }
        return nil
    }
}
