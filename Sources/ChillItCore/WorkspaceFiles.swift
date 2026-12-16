import Foundation

public struct WorkspaceEntry: Sendable {
    public let url: URL
    public let isDirectory: Bool
    public let isHidden: Bool
}

public struct WorkspaceDocument: Sendable {
    public let url: URL
    public let text: String

    private let original: Data
    private let hasByteOrderMark: Bool
    private let lineEnding: String

    fileprivate init(url: URL, original: Data) throws {
        let hasByteOrderMark = original.starts(with: Self.utf8BOM)
        let contents = hasByteOrderMark ? original.dropFirst(Self.utf8BOM.count) : original[...]
        guard let decoded = String(data: contents, encoding: .utf8), !decoded.utf8.contains(0) else {
            throw WorkspaceFileError.unsupportedText
        }

        guard let lineEnding = Self.lineEnding(of: contents) else {
            throw WorkspaceFileError.unsupportedLineEndings
        }

        self.url = url
        self.original = original
        self.hasByteOrderMark = hasByteOrderMark
        self.lineEnding = lineEnding
        self.text = lineEnding == "\r\n" ? decoded.replacingOccurrences(of: "\r\n", with: "\n") : decoded
    }

    /// The one line ending the UTF-8 bytes use ("\n" when there is none), or nil when they mix
    /// endings or use another newline (lone CR, VT, FF, NEL, LS, PS: what `Character.isNewline`
    /// accepts). Scans bytes instead of Characters, which took most of the time to open 5 MB.
    public static func lineEnding(of bytes: Data.SubSequence) -> String? {
        var sawLF = false, sawCRLF = false
        var previous: UInt8 = 0
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let byte = bytes[index]
            switch byte {
            case 0x0A:
                if previous == 0x0D { sawCRLF = true } else { sawLF = true }
            case 0x0B, 0x0C:
                return nil
            case 0x85 where previous == 0xC2:                                    // NEL
                return nil
            case 0xA8, 0xA9:                                                     // LS, PS
                if previous == 0x80, index - 2 >= bytes.startIndex, bytes[index - 2] == 0xE2 { return nil }
            default:
                break
            }
            // A CR must be followed by LF.
            if previous == 0x0D && byte != 0x0A { return nil }
            previous = byte
            index += 1
        }
        if previous == 0x0D || (sawLF && sawCRLF) { return nil }
        return sawCRLF ? "\r\n" : "\n"
    }

    /// "UTF-8" or "UTF-8 with BOM", for the status bar.
    public var encodingName: String { hasByteOrderMark ? "UTF-8 with BOM" : "UTF-8" }
    /// "LF" or "CRLF".
    public var lineEndingName: String { lineEnding == "\r\n" ? "CRLF" : "LF" }

    public func save(_ editedText: String) throws -> WorkspaceDocument {
        guard try FileIOGate.read(url) == original else {
            throw WorkspaceFileError.changedOnDisk
        }
        guard !editedText.utf8.contains(0) else {
            throw WorkspaceFileError.unsupportedText
        }
        let normalizedText = editedText.replacingOccurrences(of: "\r\n", with: "\n")
        let encodedText = normalizedText.replacingOccurrences(of: "\n", with: lineEnding)
        var updated = hasByteOrderMark ? Data(Self.utf8BOM) : Data()
        updated.append(contentsOf: encodedText.utf8)

        let savedDocument = try WorkspaceDocument(url: url, original: updated)
        try FileIOGate.write(updated, to: url, options: .atomic)
        return savedDocument
    }

    public enum DiskChange: Sendable {
        case unchanged
        /// Another program changed the file; the payload is the new version.
        case modified(WorkspaceDocument)
        case deleted
        /// The file changed into something this editor cannot open (binary, mixed line endings…).
        case unreadable(String)
    }

    /// Compares the file on disk with the version this document was read from.
    public func diskChange() -> DiskChange {
        guard FileManager.default.fileExists(atPath: url.path) else { return .deleted }
        guard let data = try? FileIOGate.read(url) else { return .deleted }
        if data == original { return .unchanged }
        do {
            return .modified(try WorkspaceDocument(url: url, original: data))
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    private static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]
}

public enum WorkspaceItem: Sendable {
    case directory(URL, [WorkspaceEntry])
    case document(WorkspaceDocument)
    case pdf(URL)
    case largeFile(URL, Int64)
}

public enum WorkspaceFiles {
    public static func open(
        _ location: URL,
        includeHidden: Bool = false,
        largeFileThresholdBytes: Int64? = nil
    ) throws -> WorkspaceItem {
        let url = location.standardizedFileURL.resolvingSymlinksInPath()
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
        if values.isDirectory == true {
            let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey]
            let children = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: keys, options: includeHidden ? [] : [.skipsHiddenFiles]
            )
            let entries = children.compactMap { child -> WorkspaceEntry? in
                guard let info = try? child.resourceValues(forKeys: Set(keys)),
                      info.isSymbolicLink != true,
                      info.isDirectory == true || info.isRegularFile == true else { return nil }
                return WorkspaceEntry(url: child, isDirectory: info.isDirectory == true, isHidden: info.isHidden == true)
            }.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
            return .directory(url, entries)
        }
        guard values.isRegularFile == true else { throw WorkspaceFileError.unsupportedItem }
        if url.pathExtension.lowercased() == "pdf" { return .pdf(url) }
        if let threshold = largeFileThresholdBytes, threshold > 0,
           let size = values.fileSize, Int64(size) >= threshold {
            return .largeFile(url, Int64(size))
        }
        return .document(try WorkspaceDocument(url: url, original: FileIOGate.read(url)))
    }
}

public enum WorkspaceFileError: LocalizedError, Equatable {
    case unsupportedItem
    case unsupportedText
    case unsupportedLineEndings
    case changedOnDisk

    public var errorDescription: String? {
        switch self {
        case .unsupportedItem: L("Choose a file or folder.")
        case .unsupportedText: L("This prototype opens UTF-8 text files.")
        case .unsupportedLineEndings: L("This file uses mixed or unsupported line endings.")
        case .changedOnDisk: L("The file changed on disk. Your edits are still open.")
        }
    }
}
