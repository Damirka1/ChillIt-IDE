import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A version such as 0.9.10, which is newer than 0.9.9.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let description: String
    private let parts: [Int]

    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        guard parts.count == 3, !parts.contains(nil) else { return nil }
        description = text
        self.parts = parts.compactMap { $0 }
    }

    public static func == (a: Self, b: Self) -> Bool { a.parts == b.parts }
    public static func < (a: Self, b: Self) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

/// The latest release, as Scripts/publish-files.py describes it on dl.damirka.space.
public struct AppRelease: Sendable {
    public struct File: Decodable, Equatable, Sendable {
        public let name: String
        public let url: URL
        public let size: Int64
        public let sha256: String

        public init(name: String, url: URL, size: Int64, sha256: String) {
            (self.name, self.url, self.size, self.sha256) = (name, url, size, sha256)
        }
    }

    public let version: AppVersion
    /// What is new in it.
    public let page: URL
    public let files: [String: File]

    public init(version: AppVersion, page: URL, files: [String: File]) {
        (self.version, self.page, self.files) = (version, page, files)
    }

    /// nil when the answer is something else, or names files of another place.
    public init?(_ json: Data) {
        struct Answer: Decodable { let version: String, page: URL, files: [String: File] }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: json), let version = AppVersion(answer.version),
              answer.page.scheme == "https", answer.page.host == "github.com",
              answer.files.values.allSatisfy({ file in
                  file.url.scheme == "https" && file.url.host == AppUpdate.address.host && file.size > 0 && file.sha256.count == 64
                      && !file.name.hasPrefix(".") && !file.name.contains { "/\\:".contains($0) }
              }) else { return nil }
        self.init(version: version, page: answer.page, files: answer.files)
    }
}

public struct AppUpdateError: LocalizedError, Sendable {
    public let errorDescription: String?
}

/// Finds and downloads a new version of the IDE. Nothing about the user or the project is sent.
public enum AppUpdate {
    public static let address = URL(string: "https://dl.damirka.space/ide/latest.json")!

    /// How this copy got here, which decides what replaces it.
    public enum Package: String, Sendable {
        case disk = "macos-arm64"
        case setup = "windows-x64"
        case zip = "windows-x64-zip"
        case appImage = "linux-x64"
        case archive = "linux-x64-tar"

        /// The file can be started; the others are unpacked by hand.
        public var isInstaller: Bool { self != .zip && self != .archive }
    }

    public static var package: Package {
        #if os(Windows)
        // The setup leaves its uninstaller beside the program.
        let folder = Bundle.main.executableURL?.deletingLastPathComponent()
        return folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("unins000.exe").path) } == true ? .setup : .zip
        #elseif os(Linux)
        return appImage == nil ? .archive : .appImage
        #else
        return .disk
        #endif
    }

    /// The AppImage this program runs from.
    private static var appImage: URL? {
        ProcessInfo.processInfo.environment["APPIMAGE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    /// nil in a build that is not a release. The packages of Windows and Linux have it in a file beside the program.
    public static let installed: AppVersion? = {
        #if os(macOS)
        let text = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        #else
        let file = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("VERSION")
        let text = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        #endif
        // 0.1.0 is what the packaging scripts write when nobody names a version.
        return text.flatMap(AppVersion.init).flatMap { $0.description == "0.1.0" ? nil : $0 }
    }()

    public static func latest(from address: URL = address) async throws -> AppRelease {
        let config = NetworkProxy.sessionConfiguration(.ephemeral)
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: URLRequest(url: address))
        guard (response as? HTTPURLResponse)?.statusCode == 200, let release = AppRelease(data) else {
            throw AppUpdateError(errorDescription: L("The server gave no version. Try again later."))
        }
        return release
    }

    // MARK: - Files

    /// Downloads the IDE opens by itself; no one else needs them.
    private static var ownFolder: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("ChillItIDE/Updates")
    }

    private static var folder: URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        switch package {
        case .disk, .setup: return ownFolder
        case .zip, .archive: return downloads
        case .appImage:
            // Beside the one in use, so it stays where the user keeps it.
            let beside = appImage?.deletingLastPathComponent()
            return beside.flatMap { FileManager.default.isWritableFile(atPath: $0.path) ? $0 : nil } ?? downloads
        }
    }

    /// Deletes the installer of an update that is in use now.
    public static func removeUsedFiles() { try? FileManager.default.removeItem(at: ownFolder) }

    /// Downloads the file, or finds it from an earlier time, and checks its hash. `progress` gets the bytes that arrived.
    public static func download(_ file: AppRelease.File, to folder: URL? = nil,
                                progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let folder = folder ?? Self.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(file.name), part = folder.appendingPathComponent(file.name + ".part")
        if let size = try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(size) == file.size, try hash(of: target) == file.sha256 {
            return target
        }
        try FileIOGate.write(Data(), to: part)
        defer { try? FileManager.default.removeItem(at: part) }
        let transfer = UpdateTransfer(file.url, to: part, size: file.size, progress: progress)
        var failures = 0
        while transfer.received < file.size {
            let before = transfer.received
            do {
                try await transfer.run()
                // The connection ended early without an error.
                if transfer.received < file.size { throw URLError(.networkConnectionLost) }
            } catch let error as URLError where error.code != .cancelled {
                failures = transfer.received > before ? 0 : failures + 1
                if failures == 5 { throw error }
                try await Task.sleep(for: .seconds(1 + 2 * failures))
            }
        }
        guard transfer.digest.hex() == file.sha256 else {
            throw AppUpdateError(errorDescription: L("The downloaded file is damaged. Try again."))
        }
        try Task.checkCancellation()
        try FileIOGate.withLock {
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: part, to: target)
        }
        #if !os(Windows)
        if file.name.hasSuffix(".AppImage") { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path) }
        #endif
        return target
    }

    private static func hash(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256Hash()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data)
        }
        return hash.hex()
    }
}

/// One file over as many connections as it takes. Its state belongs to the queue of the session while `run` waits,
/// and to the caller of `run` between two runs.
private final class UpdateTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL
    private let part: URL
    private let size: Int64
    private let progress: @Sendable (Int64) -> Void
    private(set) var digest = SHA256Hash()
    private(set) var received: Int64 = 0
    /// Not written yet. The file is open only while a part is written: on Windows, programs started meanwhile would keep it open.
    private var pending = Data()
    private var problem: (any Error)?
    private var finish: CheckedContinuation<Void, any Error>?

    init(_ url: URL, to part: URL, size: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        (self.url, self.part, self.size, self.progress) = (url, part, size, progress)
    }

    /// Goes on after the last byte that arrived.
    func run() async throws {
        try Task.checkCancellation()
        problem = nil
        var request = URLRequest(url: url)
        if received > 0 { request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
        let config = NetworkProxy.sessionConfiguration(.ephemeral)
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                finish = $0
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let answer = response as? HTTPURLResponse
        switch answer?.statusCode {
        case 206 where answer?.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(received)-") == true: break
        case 200:
            // The server may send the whole file although a part was asked for.
            guard received > 0 else { break }
            do {
                try FileIOGate.write(Data(), to: part)
                (digest, received, pending) = (SHA256Hash(), 0, Data())
            } catch { problem = error }
        default: problem = AppUpdateError(errorDescription: L("The server did not send the file (HTTP \(answer?.statusCode ?? 0))."))
        }
        completionHandler(problem == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard problem == nil else { return }
        guard received + Int64(data.count) <= size else {
            problem = AppUpdateError(errorDescription: L("The downloaded file is damaged. Try again."))
            return dataTask.cancel()
        }
        pending.append(data)
        digest.update(data)
        received += Int64(data.count)
        if pending.count >= 4 << 20 { write() }
        if problem != nil { dataTask.cancel() } else { progress(received) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if problem == nil { write() }
        let finish = finish
        self.finish = nil
        if let error = problem ?? error { finish?.resume(throwing: error) } else { finish?.resume() }
    }

    private func write() {
        guard !pending.isEmpty else { return }
        do {
            try FileIOGate.withLock {
                let handle = try FileHandle(forWritingTo: part)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: pending)
            }
            pending = Data()
        } catch { problem = error }
    }
}
