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
    private let encoding: TextFileEncoding
    /// nil when the lines end differently; each then keeps its own ending.
    private let lineEnding: String?

    /// `encoding` is known when the bytes were just written from it.
    fileprivate init(url: URL, original: Data, encoding: TextFileEncoding? = nil) throws {
        guard let encoding = encoding ?? TextFileEncoding.detect(original),
              let decoded = encoding.decode(original), !decoded.utf8.contains(0) else {
            throw WorkspaceFileError.unsupportedText
        }
        self.url = url
        self.original = original
        self.encoding = encoding
        lineEnding = Self.lineEnding(of: encoding == .utf8 ? original[...] : Data(decoded.utf8)[...])
        switch lineEnding {
        case "\r\n"?: text = decoded.replacingOccurrences(of: "\r\n", with: "\n")
        case nil: text = MixedLines(decoded).lines.joined(separator: "\n")
        default: text = decoded
        }
    }

    /// The text of a file's bytes as the editor would show them; nil when they are not text.
    static func text(of data: Data) -> String? {
        try? WorkspaceDocument(url: URL(fileURLWithPath: "/"), original: data).text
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

    /// "UTF-8", "windows-1251" and so on, for the status bar.
    public var encodingName: String { encoding.rawValue }
    /// "LF", "CRLF" or "Mixed".
    public var lineEndingName: String { lineEnding == nil ? L("Mixed") : lineEnding == "\r\n" ? "CRLF" : "LF" }

    /// Writes the text the way the file was stored. A file that was deleted meanwhile comes back
    /// only with `recreating`: the user asked for it, auto-save must not.
    public func save(_ editedText: String, recreating: Bool = false, lineEnding wanted: String? = nil) throws -> WorkspaceDocument {
        let lineEnding = wanted ?? lineEnding
        if FileManager.default.fileExists(atPath: url.path) {
            guard try FileIOGate.read(url) == original else {
                throw WorkspaceFileError.changedOnDisk
            }
        } else {
            guard recreating else { throw WorkspaceFileError.deletedOnDisk }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        guard !editedText.utf8.contains(0) else {
            throw WorkspaceFileError.unsupportedText
        }
        let normalizedText = editedText.replacingOccurrences(of: "\r\n", with: "\n")
        let storedText = if let lineEnding {
            normalizedText.replacingOccurrences(of: "\n", with: lineEnding)
        } else {
            MixedLines(encoding.decode(original) ?? "").restoringEndings(in: normalizedText)
        }
        let updated: Data
        switch encoding.encode(storedText) {
        case .success(let data): updated = data
        case .failure(let error):
            throw WorkspaceFileError.unencodable(String(error.character), encoding: encoding.rawValue)
        }

        let savedDocument = try WorkspaceDocument(url: url, original: updated, encoding: encoding)
        try FileIOGate.write(updated, to: url, options: .atomic)
        return savedDocument
    }

    public enum DiskChange: Sendable {
        case unchanged
        /// Another program changed the file; the payload is the new version.
        case modified(WorkspaceDocument)
        case deleted
        /// The file changed into something this editor cannot open, such as a binary.
        case unreadable(String)
    }

    /// Compares the file on disk with the version this document was read from.
    public func diskChange() -> DiskChange {
        guard FileManager.default.fileExists(atPath: url.path) else { return .deleted }
        guard let data = try? FileIOGate.read(url) else { return .deleted }
        if data == original { return .unchanged }
        do {
            return .modified(try WorkspaceDocument(url: url, original: data,
                                                   encoding: TextFileEncoding.detect(data, previous: encoding)))
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }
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
    case changedOnDisk
    case deletedOnDisk
    /// The text has a character the file's encoding lacks.
    case unencodable(String, encoding: String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedItem: L("Choose a file or folder.")
        case .unsupportedText: L("This file is not text.")
        case .changedOnDisk: L("The file changed on disk. Your edits are still open.")
        case .deletedOnDisk: L("The file no longer exists on disk. Save it yourself to create it again.")
        case .unencodable(let character, let encoding):
            L("The file is stored as \(encoding), which has no “\(character)”. Remove it to save.")
        }
    }
}
