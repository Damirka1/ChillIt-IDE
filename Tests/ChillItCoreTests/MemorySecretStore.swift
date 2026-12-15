@testable import ChillItCore
import Foundation

/// Stands in for the Keychain, which asks for permission and belongs to the user.
final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]
    private let refuses: Bool

    init(_ values: [String: String] = [:], refuses: Bool = false) {
        self.values = values
        self.refuses = refuses
    }

    func load(_ account: String) -> String? { lock.withLock { values[account] } }
    func save(_ secret: String, _ account: String) -> Bool {
        guard !refuses else { return false }
        lock.withLock { values[account] = secret }
        return true
    }
    func delete(_ account: String) { lock.withLock { values[account] = nil } }
}
