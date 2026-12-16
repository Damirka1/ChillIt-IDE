import Foundation

/// A file or folder on an Android device.
public struct AndroidFile: Sendable, Equatable {
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let modified: Date
}

/// Files of a device through adb. Every call waits for adb; use it off the main thread.
public struct AndroidFiles: Sendable {
    public static let home = "/sdcard"

    private let sdk: AndroidSDK
    private let deviceID: String

    public init(sdk: AndroidSDK, deviceID: String) {
        self.sdk = sdk
        self.deviceID = deviceID
    }

    public func list(_ path: String) throws -> [AndroidFile] {
        // The trailing slash enters a folder that is a link, as /sdcard is.
        let folder = AndroidInput.quoted(path.hasSuffix("/") ? path : path + "/")
        let output = try shell("cd \(folder) && find . -mindepth 1 -maxdepth 1 -exec stat -L -c '%f %s %Y %n' {} + 2>/dev/null; cd \(folder)")
        return Self.parse(output)
    }

    public func makeFolder(_ path: String) throws { _ = try shell("mkdir " + AndroidInput.quoted(path)) }
    public func delete(_ path: String) throws { _ = try shell("rm -rf " + AndroidInput.quoted(path)) }
    /// Files that are on the device under these names already.
    public struct Conflict: Error { public let names: [String] }

    /// Copies files and folders into a folder of the device. Throws `Conflict` instead of writing
    /// over something, unless `replacing`.
    public func push(_ locals: [URL], to folder: String, replacing: Bool) throws {
        guard !locals.isEmpty else { return }
        if !replacing {
            let taken = Set(try list(folder).map(\.name))
            let names = locals.map(\.lastPathComponent).filter(taken.contains)
            if !names.isEmpty { throw Conflict(names: names) }
        }
        _ = try adb(["push"] + locals.map { WorkspacePaths.display($0) } + [Self.join(folder, "")])
    }

    /// Installs an APK, over an older version of the same app if there is one.
    public func install(_ apk: URL) throws {
        let name = apk.lastPathComponent
        let output = try adb(["install", "-r", "-t", WorkspacePaths.display(apk)], failing: false)
        if let problem = AndroidRun.installProblem(output, applicationID: name) { throw DebugPreparation.Failure(problem) }
    }

    /// `target` is the folder to copy into, or the path of a copy that does not exist yet.
    public func pull(_ path: String, to target: URL) throws { _ = try adb(["pull", path, WorkspacePaths.display(target)]) }

    public static func join(_ folder: String, _ name: String) -> String { (folder.hasSuffix("/") ? folder : folder + "/") + name }

    public static func parent(of path: String) -> String {
        let parts = path.split(separator: "/").dropLast()
        return "/" + parts.joined(separator: "/")
    }

    /// Lines of mode in hex, size, time and name; folders first.
    static func parse(_ output: String) -> [AndroidFile] {
        output.split(whereSeparator: \.isNewline).compactMap { line -> AndroidFile? in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let mode = Int(fields[0], radix: 16), let size = Int64(fields[1]),
                  let time = Double(fields[2]), fields[3].hasPrefix("./") else { return nil }
            return AndroidFile(name: String(fields[3].dropFirst(2)), isDirectory: mode & 0xF000 == 0x4000, size: size,
                               modified: Date(timeIntervalSince1970: time))
        }.sorted {
            $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func shell(_ command: String) throws -> String { try adb(["shell", command]) }

    private func adb(_ arguments: [String], failing: Bool = true) throws -> String {
        // An emulator's serial changes between starts, so it is looked up.
        guard let device = AndroidDevice.connected(sdk: sdk).first(where: { $0.id == deviceID }), device.state == .ready, let serial = device.serial else {
            throw DebugPreparation.Failure(L("The device is not connected."))
        }
        let result = try ProcessRunner.run(sdk.adb.path, ["-s", serial] + arguments)
        // `install` explains a failure in its output.
        if !failing { return result.stdoutText + result.stderrText }
        guard result.succeeded else {
            let text = (result.stderrText.isEmpty ? result.stdoutText : result.stderrText).trimmingCharacters(in: .whitespacesAndNewlines)
            throw DebugPreparation.Failure(text.isEmpty ? L("adb failed (\(result.status)).") : text)
        }
        return result.stdoutText
    }
}
