import Foundation
import Dispatch
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Progress update for a JDBC driver download.
public struct DBDriverProgress: Sendable, Equatable {
    public let received: Int64
    public let total: Int64

    public var fraction: Double {
        total > 0 ? min(1, max(0, Double(received) / Double(total))) : 0
    }
}

/// Cooperative cancellation handle for an in-flight driver download.
public final class DBDriverInstallHandle: Sendable {
    private let state = Mutex<(cancelled: Bool, task: URLSessionTask?)>((false, nil))

    public init() {}

    public var isCancelled: Bool { state.withLock(\.cancelled) }

    func attach(_ task: URLSessionTask) {
        let shouldCancel = state.withLock { s -> Bool in
            s.task = task
            return s.cancelled
        }
        if shouldCancel { task.cancel() }
    }

    public func cancel() {
        let task = state.withLock { s -> URLSessionTask? in
            s.cancelled = true
            return s.task
        }
        task?.cancel()
    }
}

private final class DriverDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let expected: Int
    private let onProgress: (@Sendable (DBDriverProgress) -> Void)?
    private let done = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var statusOK = false
    private var statusCode: Int?
    private var buffer = Data()
    private var failed = false
    private var failureReason: String?
    private var cancelled = false
    private var lastReported = 0

    init(expected: Int, onProgress: (@Sendable (DBDriverProgress) -> Void)?) {
        self.expected = expected
        self.onProgress = onProgress
        self.buffer.reserveCapacity(expected)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode
        let ok = code == 200
        lock.withLock {
            statusCode = code
            statusOK = ok
            if !ok {
                failed = true
                if let code { failureReason = "HTTP \(code)" }
            }
        }
        completionHandler(ok ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let count: Int? = lock.withLock {
            guard statusOK, !failed else { return nil }
            if buffer.count + data.count > expected + 65_536 {
                failed = true
                return nil
            }
            buffer.append(data)
            if buffer.count - lastReported >= 16_384 || buffer.count >= expected {
                lastReported = buffer.count
                return buffer.count
            }
            return nil
        }
        if lock.withLock({ failed }) { dataTask.cancel(); return }
        if let count {
            onProgress?(DBDriverProgress(received: Int64(count), total: Int64(expected)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.withLock {
            if let err = error as? URLError, err.code == .cancelled {
                cancelled = true
            } else if let error {
                failed = true
                if failureReason == nil { failureReason = error.localizedDescription }
            }
        }
        done.signal()
    }

    func wait(timeout: DispatchTime, handle: DBDriverInstallHandle?) throws -> Data {
        let result = done.wait(timeout: timeout)
        if handle?.isCancelled == true || lock.withLock({ cancelled && !failed }) {
            throw CancellationError()
        }
        guard result == .success else {
            throw DBDriverError(L("Could not download the JDBC driver."))
        }
        return try lock.withLock {
            guard statusOK, !failed else {
                if let reason = failureReason, !reason.isEmpty {
                    throw DBDriverError(L("Could not download the JDBC driver.") + " (\(reason))")
                }
                throw DBDriverError(L("Could not download the JDBC driver."))
            }
            return buffer
        }
    }
}

/// Only reviewed Maven Central artifacts may be installed, including offline imports.
public struct DBDriverPackage: Sendable {
    public let name: String
    public let license: String
    public let byteCount: Int
    public let url: URL
    let digest: String

    public init?(engine: DBEngine) {
        let path: String
        switch engine {
        case .sqlite: return nil
        case .postgresql:
            name = "PostgreSQL JDBC 42.7.15"
            license = "BSD-2-Clause"
            path = "org/postgresql/postgresql/42.7.15/postgresql-42.7.15.jar"
            byteCount = 1_223_422
            digest = "9776fca62dfc84f312d5c1aff9791f6f3cf56d518a8eca4a3a8dca7a95ef8881"
        case .sqlServer:
            name = "Microsoft JDBC Driver 13.4.0"
            license = "MIT"
            path = "com/microsoft/sqlserver/mssql-jdbc/13.4.0.jre11/mssql-jdbc-13.4.0.jre11.jar"
            byteCount = 1_547_706
            digest = "e36f5237c1267983e5b88dc2169f6b9d7e50eceec6dc1ca31018e3877e14af66"
        case .mysql, .mariadb:
            name = "MariaDB Connector/J 3.5.7"
            license = "LGPL-2.1"
            path = "org/mariadb/jdbc/mariadb-java-client/3.5.7/mariadb-java-client-3.5.7.jar"
            byteCount = 763_697
            digest = "07bb1229dc184f3313a5aef4c5a6b3207c8dbaa09db4a26814c936f004b4c526"
        }
        url = URL(string: "https://repo.maven.apache.org/maven2/" + path)!
    }

    var file: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("ChillItIDE/Database/Drivers").appendingPathComponent(url.lastPathComponent)
    }

    /// Cheap availability check for the UI. Always verify again before loading code.
    public var installed: Bool { FileManager.default.fileExists(atPath: file.path) }

    func verify(_ data: Data) throws {
        guard data.count == byteCount, LocalHistoryStore.sha256Hex(data) == digest else {
            throw DBDriverError(L("The driver checksum does not match. Reinstall the driver."))
        }
    }

    /// Synchronous for the database worker. Does not run until the user confirms.
    public func install(from source: URL? = nil,
                        handle: DBDriverInstallHandle? = nil,
                        onProgress: (@Sendable (DBDriverProgress) -> Void)? = nil) throws {
        let bytes: Data
        if let source {
            guard source.isFileURL, (try source.resourceValues(forKeys: [.fileSizeKey])).fileSize == byteCount
                else { throw DBDriverError(L("Incorrect JDBC driver file.")) }
            bytes = try Data(contentsOf: source)
            onProgress?(DBDriverProgress(received: Int64(bytes.count), total: Int64(byteCount)))
        } else {
            onProgress?(DBDriverProgress(received: 0, total: Int64(byteCount)))
            let delegate = DriverDownloadDelegate(expected: byteCount, onProgress: onProgress)
            let config = NetworkProxy.sessionConfiguration(.ephemeral)
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 120
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let task = session.dataTask(with: url)
            handle?.attach(task)
            task.resume()
            bytes = try delegate.wait(timeout: .now() + 120, handle: handle)
            onProgress?(DBDriverProgress(received: Int64(bytes.count), total: Int64(byteCount)))
        }
        try verify(bytes)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: file, options: .atomic)
    }
}
