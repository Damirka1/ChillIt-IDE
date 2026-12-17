import Foundation
#if os(Windows)
import WinSDK
#endif

/// Create, rename and delete for the project tree.
public enum WorkspaceFileOperations {
    public enum Failure: LocalizedError, Equatable {
        case invalidName(String)
        case alreadyExists(String)
        case trashFailed(String)

        public var errorDescription: String? {
            switch self {
            case .invalidName(let name): L("\"\(name)\" is not a valid file name.")
            case .alreadyExists(let name): L("\(name) already exists here.")
            #if os(Windows)
            case .trashFailed(let name): L("Could not move \(name) to the Recycle Bin.")
            #else
            case .trashFailed(let name): L("Could not move \(name) to the Trash.")
            #endif
            }
        }
    }

    private static let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
    private static let reserved: Set<String> = [
        "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    ]

    /// A name Windows (and so every platform) accepts for a file or folder.
    public static func isValidName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed == name, name != ".", name != "..", !name.hasSuffix("."),
              name.unicodeScalars.allSatisfy({ !forbidden.contains($0) }) else { return false }
        let stem = name.split(separator: ".", maxSplits: 1).first.map(String.init) ?? name
        return !reserved.contains(stem.uppercased())
    }

    /// `base` + `ext`, numbered (`untitled 2.txt`) until nothing in `folder` has that name.
    public static func uniqueName(_ base: String, extension ext: String = "", in folder: URL) -> String {
        let suffix = ext.isEmpty ? "" : "." + ext
        var candidate = base + suffix
        var number = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
            candidate = "\(base) \(number)\(suffix)"
            number += 1
        }
        return candidate
    }

    /// The part of a file name a rename selects first: the name without its extension.
    public static func stemRange(of name: String) -> Range<Int> {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return 0..<name.count }
        return 0..<name.distance(from: name.startIndex, to: dot)
    }

    @discardableResult
    public static func createFile(named name: String, in folder: URL) throws -> URL {
        let url = try target(name, in: folder)
        try FileIOGate.write(Data(), to: url)
        return url
    }

    @discardableResult
    public static func createFolder(named name: String, in folder: URL) throws -> URL {
        let url = try target(name, in: folder)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    /// Renames in place; a case-only change (`readme.md` → `README.md`) is allowed.
    @discardableResult
    public static func rename(_ url: URL, to name: String) throws -> URL {
        guard isValidName(name) else { throw Failure.invalidName(name) }
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
        if name == url.lastPathComponent { return url }
        if name.lowercased() == url.lastPathComponent.lowercased() {
            // Windows file names are case-insensitive: go through a temporary name.
            let temporary = url.deletingLastPathComponent().appendingPathComponent(".rename-" + UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: temporary)
            try FileManager.default.moveItem(at: temporary, to: destination)
            return destination
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw Failure.alreadyExists(name) }
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }

    /// Moves to the Recycle Bin on Windows, Trash on macOS, or deletes elsewhere.
    public static func moveToTrash(_ url: URL) throws {
        #if os(Windows)
        // SHFileOperation takes a list ending in two NULs.
        var from = Array(url.withUnsafeFileSystemRepresentation { String(cString: $0!) }
            .replacingOccurrences(of: "/", with: "\\").utf16)
        from.append(contentsOf: [0, 0])
        let result = from.withUnsafeBufferPointer { buffer -> Int32 in
            var operation = SHFILEOPSTRUCTW()
            operation.wFunc = UINT(FO_DELETE)
            operation.pFrom = buffer.baseAddress
            operation.fFlags = FILEOP_FLAGS(FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI)
            return SHFileOperationW(&operation)
        }
        if result != 0 || FileManager.default.fileExists(atPath: url.path) {
            throw Failure.trashFailed(url.lastPathComponent)
        }
        #elseif os(macOS)
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            throw Failure.trashFailed(url.lastPathComponent)
        }
        #elseif os(Linux)
        if let gio = ProcessRunner.locate("gio") {
            let process = Process()
            process.executableURL = gio
            process.arguments = ["trash", url.path]
            if (try? FileIOGate.start(process)) != nil {
                process.waitUntilExit()
                if process.terminationStatus == 0, !FileManager.default.fileExists(atPath: url.path) {
                    return
                }
            }
        }
        try FileManager.default.removeItem(at: url)
        #else
        try FileManager.default.removeItem(at: url)
        #endif
    }

    private static func target(_ name: String, in folder: URL) throws -> URL {
        guard isValidName(name) else { throw Failure.invalidName(name) }
        let url = folder.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw Failure.alreadyExists(name) }
        return url
    }
}
