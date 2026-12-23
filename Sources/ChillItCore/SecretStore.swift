import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Security)
import Security
#endif

/// Keeps secrets (AI keys, the OpenProject refresh token) between launches.
public protocol SecretStore: Sendable {
    func load(_ account: String) -> String?
    /// Replaces the stored secret; false when the system refused, and then nothing is stored.
    @discardableResult func save(_ secret: String, _ account: String) -> Bool
    func delete(_ account: String)
}

/// The system's own store: Keychain on macOS, Credential Manager on Windows.
public struct SystemSecretStore: SecretStore {
    private let service: String

    public init(service: String) { self.service = service }

    public static let openProject = SystemSecretStore(service: "ChillIt IDE OpenProject")
    public static let aiKeys = SystemSecretStore(service: "ChillIt IDE AI key")

    #if os(Windows)
    public static let name = L("Windows Credential Manager")
    #elseif os(Linux)
    /// Without a keyring the secrets are in a plain file, and the settings say so.
    public static var name: String {
        ProcessRunner.locate("secret-tool") != nil && readFallback().isEmpty
            ? L("Linux Secret Service") : L("\(WorkspacePaths.display(fallbackFile)) (not encrypted)")
    }
    #else
    public static let name = L("macOS Keychain")
    #endif

    #if os(Windows)
    private func target(_ account: String) -> [WCHAR] { Array((service + ":" + account).utf16) + [0] }

    public func load(_ account: String) -> String? {
        var found: UnsafeMutablePointer<CREDENTIALW>?
        // 1 is CRED_TYPE_GENERIC.
        guard CredReadW(target(account), 1, 0, &found), let found else { return nil }
        defer { CredFree(found) }
        guard let blob = found.pointee.CredentialBlob, found.pointee.CredentialBlobSize > 0 else { return nil }
        return String(decoding: UnsafeBufferPointer(start: blob, count: Int(found.pointee.CredentialBlobSize)), as: UTF8.self)
    }

    public func save(_ secret: String, _ account: String) -> Bool {
        var name = target(account)
        var user = Array("ChillIt IDE".utf16) + [0]
        var blob = Array(secret.utf8)
        // CRED_MAX_CREDENTIAL_BLOB_SIZE. The old secret is out of date, so it must not stay.
        guard !blob.isEmpty, blob.count <= 2560 else {
            delete(account)
            return false
        }
        let saved = name.withUnsafeMutableBufferPointer { name in
            user.withUnsafeMutableBufferPointer { user in
                blob.withUnsafeMutableBufferPointer { blob in
                    var credential = CREDENTIALW()
                    credential.Type = 1
                    credential.TargetName = name.baseAddress
                    credential.UserName = user.baseAddress
                    credential.CredentialBlob = blob.baseAddress
                    credential.CredentialBlobSize = DWORD(blob.count)
                    credential.Persist = 2 // CRED_PERSIST_LOCAL_MACHINE: this user on this computer only.
                    return CredWriteW(&credential, 0)
                }
            }
        }
        if !saved { delete(account) }
        return saved
    }

    public func delete(_ account: String) { _ = CredDeleteW(target(account), 1, 0) }
    #elseif canImport(Security)
    private func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    public func load(_ account: String) -> String? {
        var item: CFTypeRef?
        let lookup = query(account).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ secret: String, _ account: String) -> Bool {
        // A new item belongs to the running build. Updating one made by another build would ask for permission.
        delete(account)
        let item = query(account).merging([kSecValueData: Data(secret.utf8), kSecAttrLabel: service]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    public func delete(_ account: String) {
        // An item made by another build (before an update) has another owner, and SecItemDelete refuses it.
        // The older call removes it without asking the user.
        guard SecItemDelete(query(account) as CFDictionary) == errSecInvalidOwnerEdit else { return }
        var item: CFTypeRef?
        let lookup = query(account).merging([kSecReturnRef: true]) { $1 }
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess, let item,
              CFGetTypeID(item) == SecKeychainItemGetTypeID() else { return }
        SecKeychainItemDelete(item as! SecKeychainItem)
    }
    #elseif os(Linux)
    private static var fallbackFile: URL {
        let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
        return base.appendingPathComponent("chillit-ide/secrets.json")
    }

    private func fallbackKey(_ account: String) -> String { "\(service):\(account)" }

    private static func readFallback() -> [String: String] {
        guard let data = try? Data(contentsOf: fallbackFile),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    private static func writeFallback(_ dict: [String: String]) -> Bool {
        let file = fallbackFile
        do {
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // The folder first: the new file is readable by others until its own permissions are set.
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            let data = try JSONEncoder().encode(dict)
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        } catch {
            return false
        }
    }

    public func load(_ account: String) -> String? {
        if let tool = ProcessRunner.locate("secret-tool") {
            let p = Process()
            p.executableURL = tool
            p.arguments = ["lookup", "service", service, "account", account]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            if (try? FileIOGate.start(p)) != nil {
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    if let str = String(data: data, encoding: .utf8), !str.isEmpty {
                        return str
                    }
                }
            }
        }
        return Self.readFallback()[fallbackKey(account)]
    }

    public func save(_ secret: String, _ account: String) -> Bool {
        if let tool = ProcessRunner.locate("secret-tool") {
            let p = Process()
            p.executableURL = tool
            p.arguments = ["store", "--label=\(service)", "service", service, "account", account]
            let input = Pipe()
            p.standardInput = input
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            if (try? FileIOGate.start(p)) != nil {
                input.fileHandleForWriting.write(Data(secret.utf8))
                input.fileHandleForWriting.closeFile()
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    // A copy from the time before the keyring worked.
                    var dict = Self.readFallback()
                    if dict.removeValue(forKey: fallbackKey(account)) != nil { _ = Self.writeFallback(dict) }
                    return true
                }
            }
        }
        var dict = Self.readFallback()
        dict[fallbackKey(account)] = secret
        return Self.writeFallback(dict)
    }

    public func delete(_ account: String) {
        if let tool = ProcessRunner.locate("secret-tool") {
            let p = Process()
            p.executableURL = tool
            p.arguments = ["clear", "service", service, "account", account]
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            if (try? FileIOGate.start(p)) != nil {
                p.waitUntilExit()
            }
        }
        var dict = Self.readFallback()
        if dict.removeValue(forKey: fallbackKey(account)) != nil {
            _ = Self.writeFallback(dict)
        }
    }
    #else
    public func load(_ account: String) -> String? { nil }
    public func save(_ secret: String, _ account: String) -> Bool { false }
    public func delete(_ account: String) {}
    #endif
}

/// Writes AI keys to the secret store. The settings file never contains them.
public final class AIKeyVault: @unchecked Sendable {
    public struct Loaded: Sendable {
        public var keys: [String: String] = [:]
        /// Every key found in the settings file is now in the store.
        public var migrated = true
    }

    private let store: SecretStore
    private let queue = DispatchQueue(label: "chillit.ai-keys")
    private let lock = NSLock()
    private var pending: [String: String] = [:]
    private var loaded: Loaded?
    private var failed = false

    public init(store: SecretStore) { self.store = store }

    /// Reads the keys in the background: the system may ask the user for permission first.
    /// `legacy` keys come from a settings file of an earlier version and move to the store.
    public func load(_ ids: [String], legacy: [String: String], done: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            var result = Loaded()
            for (id, key) in legacy where !store.save(key, id) { result.migrated = false }
            for id in ids { result.keys[id] = store.load(id) }
            lock.withLock {
                loaded = result
                if !result.migrated { failed = true }
            }
            done()
        }
    }

    /// Stores the key shortly after typing stops. An empty key is deleted.
    public func set(_ key: String, for id: String, done: @escaping @Sendable () -> Void) {
        lock.withLock { pending[id] = key }
        queue.asyncAfter(deadline: .now() + .milliseconds(600)) { [weak self] in
            guard let self else { return }
            self.write()
            done()
        }
    }

    /// Writes what is still waiting, before the app closes.
    public func flush() {
        guard lock.withLock({ !pending.isEmpty }) else { return }
        queue.sync { write() }
    }

    private func write() {
        for (id, key) in lock.withLock({ defer { pending = [:] }; return pending }) {
            if key.isEmpty { store.delete(id) } else if !store.save(key, id) { lock.withLock { failed = true } }
        }
    }

    public func takeLoaded() -> Loaded? { lock.withLock { defer { loaded = nil }; return loaded } }
    /// Whether a key could not be stored since the last call.
    public func takeFailure() -> Bool { lock.withLock { defer { failed = false }; return failed } }
}
