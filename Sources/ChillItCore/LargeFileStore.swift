import Foundation
import Synchronization

/// Detected log severity level for fast color-coding in large-file / log mode.
public enum LogLevel: String, Sendable, Equatable {
    case error, warn, info, debug

    public static func detect(in line: String) -> LogLevel? {
        guard !line.isEmpty else { return nil }
        // Fast ASCII scan over the first 160 characters where log levels almost always appear.
        let sample = line.prefix(160).uppercased()
        if sample.contains("ERROR") || sample.contains("FATAL") || sample.contains("CRITICAL") || sample.contains("EXCEPTION") {
            return .error
        }
        if sample.contains("WARN") {
            return .warn
        }
        if sample.contains("INFO") {
            return .info
        }
        if sample.contains("DEBUG") || sample.contains("TRACE") {
            return .debug
        }
        return nil
    }
}

/// A streaming search match in a large file (0-based line and column).
public struct LargeFileMatch: Sendable, Equatable {
    public let line: Int
    public let column: Int
    public let length: Int

    public init(line: Int, column: Int, length: Int) {
        self.line = line
        self.column = column
        self.length = length
    }
}

/// Paged, low-memory reader for multi-gigabyte text and log files.
///
/// Uses a sparse line-offset checkpoint index (1 UInt64 per 64 lines -> ~2.5 MB for a 1 GB file),
/// indexes the first 256 KB synchronously for instant first-frame rendering, and indexes the rest
/// in the background in 4 MB chunks. Only a small LRU window of decoded pages stays in memory.
public final class LargeFileStore: @unchecked Sendable {
    public static let checkpointStride = 64
    public static let maxLineBytes = 16 * 1024
    private static let initialSyncBytes = 256 * 1024
    private static let indexChunkBytes = 4 * 1024 * 1024
    private static let maxCachedPages = 32

    public let url: URL
    private let lock = NSLock()
    private let readHandle: FileHandle
    private var checkpoints: [UInt64] = [0]
    private var _totalFileBytes: UInt64
    private var _indexedBytes: UInt64 = 0
    private var _lineCount: Int = 1
    private var _isFullyIndexed: Bool = false
    private let cancelIndexing = Atomic(false)

    // Simple LRU page cache: pageIndex -> decoded lines (up to `checkpointStride` lines).
    private var pageCache: [Int: [String]] = [:]
    private var pageOrder: [Int] = []

    public init(url: URL) throws {
        self.url = url
        self.readHandle = try FileHandle(forReadingFrom: url)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        self._totalFileBytes = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        try indexInitialSlice()
    }

    deinit {
        cancelIndexing.store(true, ordering: .relaxed)
        try? readHandle.close()
    }

    public var totalFileBytes: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return _totalFileBytes
    }

    public var indexedBytes: UInt64 {
        lock.lock(); defer { lock.unlock() }
        return _indexedBytes
    }

    public var lineCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _lineCount
    }

    public var isFullyIndexed: Bool {
        lock.lock(); defer { lock.unlock() }
        return _isFullyIndexed
    }

    public var indexingProgress: Double {
        lock.lock(); defer { lock.unlock() }
        guard _totalFileBytes > 0 else { return 1.0 }
        if _isFullyIndexed { return 1.0 }
        return min(1.0, Double(_indexedBytes) / Double(_totalFileBytes))
    }

    /// Cancels background indexing.
    public func stopIndexing() {
        cancelIndexing.store(true, ordering: .relaxed)
    }

    /// Synchronously indexes the first 256 KB so the viewport renders immediately (< 10 ms).
    private func indexInitialSlice() throws {
        try readHandle.seek(toOffset: 0)
        let data = try readHandle.read(upToCount: Self.initialSyncBytes) ?? Data()
        lock.lock()
        defer { lock.unlock() }
        scanChunkLocked(data, baseOffset: 0)
        _indexedBytes = UInt64(data.count)
        if _indexedBytes >= _totalFileBytes {
            _isFullyIndexed = true
        }
    }

    /// Continues indexing the remainder of the file on a background queue, calling `onProgress` periodically.
    public func startBackgroundIndexing(
        queue: DispatchQueue = DispatchQueue.global(qos: .userInitiated),
        onProgress: @escaping @Sendable () -> Void
    ) {
        guard !isFullyIndexed else {
            onProgress()
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            guard let handle = try? FileHandle(forReadingFrom: self.url) else { return }
            defer { try? handle.close() }

            var offset = self.indexedBytes
            try? handle.seek(toOffset: offset)
            var lastNotify = DispatchTime.now().uptimeNanoseconds

            while !self.cancelIndexing.load(ordering: .relaxed) {
                guard let chunk = try? handle.read(upToCount: Self.indexChunkBytes), !chunk.isEmpty else {
                    break
                }
                self.lock.lock()
                self.scanChunkLocked(chunk, baseOffset: offset)
                offset += UInt64(chunk.count)
                self._indexedBytes = offset
                if offset > self._totalFileBytes { self._totalFileBytes = offset }
                self.lock.unlock()

                let now = DispatchTime.now().uptimeNanoseconds
                if now - lastNotify > 120_000_000 { // ~8 Hz UI updates
                    lastNotify = now
                    onProgress()
                }
            }

            if !self.cancelIndexing.load(ordering: .relaxed) {
                self.lock.lock()
                self._isFullyIndexed = true
                self._totalFileBytes = max(self._totalFileBytes, self._indexedBytes)
                self.lock.unlock()
                onProgress()
            }
        }
    }

    /// Checks whether the file grew on disk (Tail mode) and indexes only the newly appended bytes.
    @discardableResult
    public func pollAppendedData() -> Bool {
        guard isFullyIndexed,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let diskSize = (attrs[.size] as? NSNumber)?.uint64Value else {
            return false
        }
        let currentOffset = indexedBytes
        guard diskSize > currentOffset else { return false }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }

        var offset = currentOffset
        try? handle.seek(toOffset: offset)
        var appended = false

        while offset < diskSize {
            let toRead = Int(min(UInt64(Self.indexChunkBytes), diskSize - offset))
            guard let chunk = try? handle.read(upToCount: toRead), !chunk.isEmpty else { break }
            lock.lock()
            let lastPage = max(0, (_lineCount - 1) / Self.checkpointStride)
            pageCache.removeValue(forKey: lastPage)
            scanChunkLocked(chunk, baseOffset: offset)
            offset += UInt64(chunk.count)
            _indexedBytes = offset
            _totalFileBytes = max(_totalFileBytes, offset)
            lock.unlock()
            appended = true
        }
        return appended
    }

    /// Returns the decoded text of 0-based `index`, reading from disk only when its 64-line page is not cached.
    public func line(at index: Int) -> String {
        guard index >= 0 else { return "" }
        let pageIndex = index / Self.checkpointStride
        let inPage = index % Self.checkpointStride

        lock.lock()
        if let cached = pageCache[pageIndex] {
            touchPageLocked(pageIndex)
            lock.unlock()
            return inPage < cached.count ? cached[inPage] : ""
        }
        guard pageIndex < checkpoints.count else {
            lock.unlock()
            return ""
        }
        let startOffset = checkpoints[pageIndex]
        let endOffset: UInt64
        if pageIndex + 1 < checkpoints.count {
            endOffset = checkpoints[pageIndex + 1]
        } else {
            endOffset = min(_indexedBytes, startOffset + UInt64(Self.checkpointStride * Self.maxLineBytes))
        }
        let maxBytes = Int(min(endOffset - startOffset, UInt64(Self.checkpointStride * Self.maxLineBytes)))
        let chunkData: Data
        do {
            try readHandle.seek(toOffset: startOffset)
            chunkData = try readHandle.read(upToCount: max(0, maxBytes)) ?? Data()
        } catch {
            lock.unlock()
            return ""
        }
        let decoded = Self.splitPage(chunkData, limit: Self.checkpointStride)
        pageCache[pageIndex] = decoded
        touchPageLocked(pageIndex)
        while pageOrder.count > Self.maxCachedPages {
            let evicted = pageOrder.removeFirst()
            pageCache.removeValue(forKey: evicted)
        }
        lock.unlock()
        return inPage < decoded.count ? decoded[inPage] : ""
    }

    /// Streams through the file on disk to find matching lines (substring or regex), calling `onProgress`
    /// and respecting `cancelled()`. Returns 0-based original line indices.
    public func filterLines(
        query: String,
        isRegex: Bool,
        caseSensitive: Bool,
        maxResults: Int = 200_000,
        cancelled: () -> Bool,
        onProgress: ((Double) -> Void)? = nil
    ) -> [Int] {
        guard !query.isEmpty else { return [] }
        let regex: NSRegularExpression?
        if isRegex {
            let opts: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
            guard let compiled = try? NSRegularExpression(pattern: query, options: opts) else { return [] }
            regex = compiled
        } else {
            regex = nil
        }
        let compareOpts: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]

        var matchedLines: [Int] = []
        streamLines(cancelled: cancelled, onProgress: onProgress) { lineIdx, text in
            if matchedLines.count >= maxResults { return false }
            let hit: Bool
            if let regex {
                let ns = text as NSString
                hit = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
            } else {
                hit = text.range(of: query, options: compareOpts) != nil
            }
            if hit { matchedLines.append(lineIdx) }
            return true
        }
        return matchedLines
    }

    /// Streams through the file on disk to find search matches (with line, column, length).
    public func streamSearch(
        query: String,
        isRegex: Bool,
        caseSensitive: Bool,
        maxMatches: Int = 50_000,
        cancelled: () -> Bool,
        onProgress: ((Double) -> Void)? = nil
    ) -> [LargeFileMatch] {
        guard !query.isEmpty else { return [] }
        let regex: NSRegularExpression?
        if isRegex {
            let opts: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
            guard let compiled = try? NSRegularExpression(pattern: query, options: opts) else { return [] }
            regex = compiled
        } else {
            regex = nil
        }
        let compareOpts: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]

        var matches: [LargeFileMatch] = []
        streamLines(cancelled: cancelled, onProgress: onProgress) { lineIdx, text in
            if matches.count >= maxMatches { return false }
            if let regex {
                let ns = text as NSString
                for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    if let swiftRange = Range(m.range, in: text) {
                        let col = text.distance(from: text.startIndex, to: swiftRange.lowerBound)
                        let len = text.distance(from: swiftRange.lowerBound, to: swiftRange.upperBound)
                        matches.append(LargeFileMatch(line: lineIdx, column: col, length: max(1, len)))
                        if matches.count >= maxMatches { return false }
                    }
                }
            } else {
                var cursor = text.startIndex
                while cursor < text.endIndex,
                      let r = text.range(of: query, options: compareOpts, range: cursor..<text.endIndex) {
                    let col = text.distance(from: text.startIndex, to: r.lowerBound)
                    let len = text.distance(from: r.lowerBound, to: r.upperBound)
                    matches.append(LargeFileMatch(line: lineIdx, column: col, length: max(1, len)))
                    if matches.count >= maxMatches { return false }
                    cursor = r.upperBound
                }
            }
            return true
        }
        return matches
    }

    /// Generates a synthetic log file of `sizeBytes` (e.g. 1 GB) for benchmarks.
    public static func generateBenchmarkFile(at url: URL, sizeBytes: Int64) throws {
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }

        let sampleBlock = """
        2026-12-14 12:00:00.123 [INFO]  WorkerPool: processed batch #1042 in 4.2ms (items=128)
        2026-12-14 12:00:00.125 [DEBUG] CacheStore: hit ratio 98.4% (pages=32, evicted=0)
        2026-12-14 12:00:00.130 [WARN]  NetworkIO: slow response from upstream node-03 (latency=245ms)
        2026-12-14 12:00:00.135 [ERROR] AuthService: token validation failed for session=9a8b7c6d
        """ + "\n"
        var chunk = Data()
        chunk.reserveCapacity(4 * 1024 * 1024)
        let blockData = Data(sampleBlock.utf8)
        while chunk.count + blockData.count <= 4 * 1024 * 1024 {
            chunk.append(blockData)
        }

        var written: Int64 = 0
        while written < sizeBytes {
            let remaining = sizeBytes - written
            if remaining >= Int64(chunk.count) {
                try handle.write(contentsOf: chunk)
                written += Int64(chunk.count)
            } else {
                try handle.write(contentsOf: chunk.prefix(Int(remaining)))
                written += remaining
            }
        }
    }

    // MARK: - Internals

    private func scanChunkLocked(_ data: Data, baseOffset: UInt64) {
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = raw.count
            for i in 0..<count where ptr[i] == 0x0A {
                let nextLineStart = baseOffset + UInt64(i) + 1
                _lineCount += 1
                if (_lineCount - 1) % Self.checkpointStride == 0 {
                    checkpoints.append(nextLineStart)
                }
            }
        }
    }

    private func touchPageLocked(_ pageIndex: Int) {
        if let existing = pageOrder.firstIndex(of: pageIndex) {
            pageOrder.remove(at: existing)
        }
        pageOrder.append(pageIndex)
    }

    private static func splitPage(_ data: Data, limit: Int) -> [String] {
        var lines: [String] = []
        lines.reserveCapacity(limit)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var start = 0
            for i in 0..<bytes.count {
                if bytes[i] == 0x0A {
                    let end = (i > start && bytes[i - 1] == 0x0D) ? i - 1 : i
                    let cappedEnd = min(end, start + maxLineBytes)
                    lines.append(String(decoding: bytes[start..<cappedEnd], as: UTF8.self))
                    start = i + 1
                    if lines.count >= limit { return }
                }
            }
            if start <= bytes.count && lines.count < limit {
                let end = (bytes.count > start && bytes[bytes.count - 1] == 0x0D) ? bytes.count - 1 : bytes.count
                let cappedEnd = min(end, start + maxLineBytes)
                lines.append(String(decoding: bytes[start..<cappedEnd], as: UTF8.self))
            }
        }
        return lines
    }

    private func streamLines(
        cancelled: () -> Bool,
        onProgress: ((Double) -> Void)?,
        visit: (Int, String) -> Bool
    ) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let total = max(1, totalFileBytes)
        var bytesRead: UInt64 = 0
        var lineIndex = 0
        var carry = Data()
        var lastNotify = DispatchTime.now().uptimeNanoseconds

        while !cancelled() {
            guard let chunk = try? handle.read(upToCount: Self.indexChunkBytes), !chunk.isEmpty else { break }
            bytesRead += UInt64(chunk.count)

            var shouldContinue = true
            chunk.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                var start = 0
                for i in 0..<bytes.count {
                    if bytes[i] == 0x0A {
                        let lineStr: String
                        if !carry.isEmpty {
                            let end = (i > start && bytes[i - 1] == 0x0D) ? i - 1 : i
                            carry.append(contentsOf: bytes[start..<end])
                            if carry.last == 0x0D { carry.removeLast() }
                            lineStr = String(decoding: carry.prefix(Self.maxLineBytes), as: UTF8.self)
                            carry.removeAll(keepingCapacity: true)
                        } else {
                            let end = (i > start && bytes[i - 1] == 0x0D) ? i - 1 : i
                            let capped = min(end, start + Self.maxLineBytes)
                            lineStr = String(decoding: bytes[start..<capped], as: UTF8.self)
                        }
                        if !visit(lineIndex, lineStr) {
                            shouldContinue = false
                            return
                        }
                        lineIndex += 1
                        start = i + 1
                    }
                }
                if start < bytes.count {
                    let tail = bytes[start..<bytes.count]
                    if carry.count < Self.maxLineBytes {
                        carry.append(contentsOf: tail.prefix(Self.maxLineBytes - carry.count))
                    }
                }
            }
            if !shouldContinue { return }
            let now = DispatchTime.now().uptimeNanoseconds
            if now - lastNotify > 100_000_000 {
                lastNotify = now
                onProgress?(min(1.0, Double(bytesRead) / Double(total)))
            }
        }
        if !cancelled(), !carry.isEmpty {
            if carry.last == 0x0D { carry.removeLast() }
            _ = visit(lineIndex, String(decoding: carry, as: UTF8.self))
        }
        onProgress?(1.0)
    }
}
