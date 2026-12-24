import Foundation

/// A single local history snapshot recorded independently of Git.
public struct LocalHistoryEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    /// Normalized display path (`/` separated).
    public let path: String
    public let timestamp: Date
    public let label: String
    public let contentHash: String
    public let byteSize: Int
    public let wasDeleted: Bool

    public init(
        id: UUID = UUID(),
        path: String,
        timestamp: Date = Date(),
        label: String,
        contentHash: String,
        byteSize: Int,
        wasDeleted: Bool = false
    ) {
        self.id = id
        self.path = path
        self.timestamp = timestamp
        self.label = label
        self.contentHash = contentHash
        self.byteSize = byteSize
        self.wasDeleted = wasDeleted
    }

    public var fileName: String {
        (path as NSString).lastPathComponent
    }
}

/// Retention and size limits for `LocalHistoryStore`.
public struct LocalHistoryPolicy: Codable, Sendable, Equatable {
    public var maxAgeDays: Int
    public var maxTotalBytes: Int
    public var maxFileBytes: Int

    public init(
        maxAgeDays: Int = 30,
        maxTotalBytes: Int = 200 * 1024 * 1024,
        maxFileBytes: Int = 5 * 1024 * 1024
    ) {
        self.maxAgeDays = max(1, maxAgeDays)
        self.maxTotalBytes = max(64 * 1024, maxTotalBytes)
        self.maxFileBytes = max(1024, maxFileBytes)
    }
}

/// Content-addressed local history store persisted outside the project (in Application Support).
/// Thread-safe; all file I/O is synchronous and should be invoked from a background queue.
public final class LocalHistoryStore: @unchecked Sendable {
    public let root: URL
    private let blobsDirectory: URL
    private let indexURL: URL
    private let legacyIndexURL: URL
    private let lock = NSLock()
    private var entriesCache: [LocalHistoryEntry]?
    private var lastPruneDate: Date?
    private var recordsSincePrune = 0
    public var policy: LocalHistoryPolicy

    public static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ChillItIDE/LocalHistory", isDirectory: true)
    }

    public init(root: URL = LocalHistoryStore.defaultRoot, policy: LocalHistoryPolicy = LocalHistoryPolicy()) {
        self.root = root
        self.blobsDirectory = root.appendingPathComponent("blobs", isDirectory: true)
        self.indexURL = root.appendingPathComponent("index.jsonl")
        self.legacyIndexURL = root.appendingPathComponent("index.json")
        self.policy = policy
    }

    /// Reads file bytes synchronously if it is a regular file within `maxFileBytes`.
    /// Call before destructive operations (delete/rename/rollback/refactor) so bytes are captured
    /// before disk mutation, then pass the returned `Data` to `record(...)` on a background queue.
    public static func readSnapshotData(at url: URL, maxFileBytes: Int) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              (values.fileSize ?? 0) <= maxFileBytes else {
            return nil
        }
        return try? FileIOGate.read(url)
    }

    /// Normalizes a file URL into a canonical `/` key (lowercased on Windows for case-insensitive matching).
    public static func canonicalPath(_ url: URL) -> String {
        WorkspacePaths.display(url.standardizedFileURL)
    }

    private static func matchKey(_ path: String) -> String {
        #if os(Windows)
        path.lowercased()
        #else
        path
        #endif
    }

    /// Records a snapshot of `content` for `url`. Returns nil if skipped (e.g. exceeds `maxFileBytes`).
    @discardableResult
    public func record(
        url: URL,
        content: Data,
        label: String,
        wasDeleted: Bool = false,
        at date: Date = Date()
    ) -> LocalHistoryEntry? {
        guard content.count <= policy.maxFileBytes else { return nil }
        let hash = Self.sha256Hex(content)
        let displayPath = Self.canonicalPath(url)
        let key = Self.matchKey(displayPath)

        lock.lock()
        defer { lock.unlock() }

        var all = loadIndexLocked()
        // Deduplicate identical consecutive snapshots for the same path unless deletion state changed.
        if let latest = all.last(where: { Self.matchKey($0.path) == key }),
           latest.contentHash == hash, latest.wasDeleted == wasDeleted, !wasDeleted {
            return latest
        }

        ensureDirectoriesLocked()
        let blobURL = blobsDirectory.appendingPathComponent(hash)
        if !FileManager.default.fileExists(atPath: blobURL.path) {
            try? FileIOGate.write(content, to: blobURL, options: .atomic)
        }

        let entry = LocalHistoryEntry(
            path: displayPath,
            timestamp: date,
            label: label,
            contentHash: hash,
            byteSize: content.count,
            wasDeleted: wasDeleted
        )
        all.append(entry)
        entriesCache = all
        appendIndexEntryLocked(entry)
        recordsSincePrune += 1
        if shouldAutoPruneLocked(now: date) {
            pruneLocked(now: date)
        }
        return entry
    }

    /// Reads `url` from disk and records a snapshot if readable and within size limits.
    @discardableResult
    public func recordFile(
        at url: URL,
        label: String,
        wasDeleted: Bool = false,
        at date: Date = Date()
    ) -> LocalHistoryEntry? {
        guard let data = Self.readSnapshotData(at: url, maxFileBytes: policy.maxFileBytes) else {
            return nil
        }
        return record(url: url, content: data, label: label, wasDeleted: wasDeleted, at: date)
    }

    /// Returns snapshots for a single file, newest first.
    public func entries(for url: URL) -> [LocalHistoryEntry] {
        let key = Self.matchKey(Self.canonicalPath(url))
        lock.lock()
        let all = loadIndexLocked()
        lock.unlock()
        return all.filter { Self.matchKey($0.path) == key }
            .sorted { $0.timestamp > $1.timestamp }
    }

    /// Returns snapshots for all files inside `folder` (including deleted files), newest first.
    public func entries(inFolder folder: URL) -> [LocalHistoryEntry] {
        let raw = Self.canonicalPath(folder)
        let prefix = Self.matchKey(raw.hasSuffix("/") ? raw : raw + "/")
        lock.lock()
        let all = loadIndexLocked()
        lock.unlock()
        return all.filter { Self.matchKey($0.path).hasPrefix(prefix) }
            .sorted { $0.timestamp > $1.timestamp }
    }

    /// Returns the most recent snapshot for each file inside `folder` that no longer exists on disk.
    public func deletedFiles(inFolder folder: URL) -> [LocalHistoryEntry] {
        let folderEntries = entries(inFolder: folder)
        var seen: Set<String> = []
        var deleted: [LocalHistoryEntry] = []
        let fm = FileManager.default
        for entry in folderEntries {
            let key = Self.matchKey(entry.path)
            guard seen.insert(key).inserted else { continue }
            if !fm.fileExists(atPath: entry.path) {
                deleted.append(entry)
            }
        }
        return deleted
    }

    /// Loads the stored bytes for an entry.
    public func content(for entry: LocalHistoryEntry) -> Data? {
        let blobURL = blobsDirectory.appendingPathComponent(entry.contentHash)
        return try? FileIOGate.read(blobURL)
    }

    /// Loads the stored UTF-8 text for an entry, if valid UTF-8.
    public func text(for entry: LocalHistoryEntry) -> String? {
        guard let data = content(for: entry) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Generates a unified diff from `entry` (before) to `currentText` (after).
    public func unifiedDiff(entry: LocalHistoryEntry, against currentText: String) -> String {
        let oldText = text(for: entry) ?? ""
        return ParsedDiff.generateUnified(
            old: oldText,
            new: currentText,
            oldLabel: "history/\(entry.fileName)",
            newLabel: "current/\(entry.fileName)"
        )
    }

    /// Removes entries older than `policy.maxAgeDays`, trims oldest entries to fit `policy.maxTotalBytes`,
    /// and deletes unreferenced blob files.
    public func prune(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(now: now)
    }

    private func shouldAutoPruneLocked(now: Date) -> Bool {
        if recordsSincePrune >= 64 { return true }
        guard let last = lastPruneDate else { return false }
        return now.timeIntervalSince(last) >= 3600
    }

    private func pruneLocked(now: Date) {
        lastPruneDate = now
        recordsSincePrune = 0

        let cutoff = now.addingTimeInterval(-TimeInterval(policy.maxAgeDays) * 86_400)
        var kept = loadIndexLocked().filter { $0.timestamp >= cutoff }

        // Enforce maxTotalBytes across unique referenced blobs, dropping oldest entries first.
        kept.sort { $0.timestamp < $1.timestamp }
        var hashSize: [String: Int] = [:]
        var hashRefCount: [String: Int] = [:]
        for entry in kept {
            hashSize[entry.contentHash] = entry.byteSize
            hashRefCount[entry.contentHash, default: 0] += 1
        }
        var totalBytes = hashSize.values.reduce(0, +)
        var dropCount = 0
        while totalBytes > policy.maxTotalBytes && dropCount < kept.count {
            let dropped = kept[dropCount]
            dropCount += 1
            let remaining = (hashRefCount[dropped.contentHash] ?? 1) - 1
            if remaining <= 0 {
                hashRefCount.removeValue(forKey: dropped.contentHash)
                totalBytes -= hashSize.removeValue(forKey: dropped.contentHash) ?? 0
            } else {
                hashRefCount[dropped.contentHash] = remaining
            }
        }
        if dropCount > 0 {
            kept.removeFirst(dropCount)
        }

        saveIndexLocked(kept)

        // Sweep orphaned blobs on disk.
        let liveHashes = Set(kept.map(\.contentHash))
        if let files = try? FileManager.default.contentsOfDirectory(at: blobsDirectory, includingPropertiesForKeys: nil) {
            for file in files where !liveHashes.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Number of unique blob files currently stored on disk (useful for diagnostics and tests).
    public var storedBlobCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return ((try? FileManager.default.contentsOfDirectory(atPath: blobsDirectory.path)) ?? []).count
    }

    // MARK: - Persistence

    private func ensureDirectoriesLocked() {
        try? FileManager.default.createDirectory(at: blobsDirectory, withIntermediateDirectories: true)
    }

    private func loadIndexLocked() -> [LocalHistoryEntry] {
        if let cached = entriesCache { return cached }
        let decoder = JSONDecoder()
        if let data = try? FileIOGate.read(indexURL),
           let text = String(data: data, encoding: .utf8) {
            var entries: [LocalHistoryEntry] = []
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                if let entry = try? decoder.decode(LocalHistoryEntry.self, from: Data(line.utf8)) {
                    entries.append(entry)
                }
            }
            entriesCache = entries
            return entries
        }
        // Migrate legacy index.json if present.
        if let data = try? FileIOGate.read(legacyIndexURL),
           let decoded = try? decoder.decode([LocalHistoryEntry].self, from: data) {
            entriesCache = decoded
            saveIndexLocked(decoded)
            try? FileManager.default.removeItem(at: legacyIndexURL)
            return decoded
        }
        entriesCache = []
        return []
    }

    private func appendIndexEntryLocked(_ entry: LocalHistoryEntry) {
        ensureDirectoriesLocked()
        guard var data = try? JSONEncoder().encode(entry) else { return }
        data.append(0x0A)
        let fm = FileManager.default
        if !fm.fileExists(atPath: indexURL.path) {
            try? FileIOGate.write(data, to: indexURL, options: .atomic)
            return
        }
        if let handle = try? FileHandle(forWritingTo: indexURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else if let all = entriesCache {
            saveIndexLocked(all)
        }
    }

    private func saveIndexLocked(_ entries: [LocalHistoryEntry]) {
        entriesCache = entries
        ensureDirectoriesLocked()
        let encoder = JSONEncoder()
        var buffer = Data()
        for entry in entries {
            if let line = try? encoder.encode(entry) {
                buffer.append(line)
                buffer.append(0x0A)
            }
        }
        try? FileIOGate.write(buffer, to: indexURL, options: .atomic)
    }

    static func sha256Hex(_ data: Data) -> String {
        var hash = SHA256Hash()
        hash.update(data)
        return hash.hex()
    }
}
