import Foundation
import Dispatch
import Synchronization
import ChillItCore

/// Alloy runs its own event loop on Windows. Return completions through the
/// frame pump rather than relying on the platform's main dispatch queue.
final class DatabaseEvents: Sendable {
    private let events = Mutex<[@MainActor @Sendable () -> Void]>([])
    private let wake: @Sendable () -> Void
    init(wake: @escaping @Sendable () -> Void) { self.wake = wake }

    func post(_ action: @escaping @MainActor @Sendable () -> Void) {
        events.withLock { $0.append(action) }
        wake()
    }

    @MainActor func drain() {
        let ready = events.withLock { queue in
            let ready = queue
            queue.removeAll(keepingCapacity: true)
            return ready
        }
        for action in ready { action() }
    }

    func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T,
                                 then: @escaping @MainActor @Sendable (Result<T, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let result = Result { try work() }
            post { then(result) }
        }
    }
}

enum DatabaseRequest: Sendable {
    case run([String])
    case apply([DBWriteStatement])
    case manual(Bool)
    case commit
    case rollback
}

struct DatabaseResponse: Sendable {
    var results: [DBResult] = []
    var error: String?
    var transaction = false
    var manual = false
    var duration = 0.0
}

/// The worker owns one physical connection for the lifetime of a console.
/// Only cancellation crosses queues. A cancelled batch never starts its next query.
final class DatabaseWorker: Sendable {
    private struct State {
        var connection: DBConnection?
        var cancelled = false
        var closed = false
        var manual = false
    }
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "ChillIt.SQL", qos: .userInitiated)
    private let events: DatabaseEvents
    let profile: DBProfile
    private let password: String

    init(profile: DBProfile, password: String, events: DatabaseEvents) {
        self.profile = profile
        self.password = password
        self.events = events
    }

    func submit(_ request: DatabaseRequest, then: @escaping @MainActor @Sendable (DatabaseResponse) -> Void) {
        state.withLock { $0.cancelled = false }
        queue.async { [self] in
            guard !state.withLock({ $0.closed }) else { return }
            let reply = perform(request)
            events.post { then(reply) }
        }
    }

    private func perform(_ request: DatabaseRequest) -> DatabaseResponse {
        let start = ProcessInfo.processInfo.systemUptime
        var reply = DatabaseResponse()
        do {
            let db: DBConnection
            if let existing = state.withLock({ $0.connection }) {
                db = existing
            } else {
                db = try DBConnection(profile: profile, password: password)
                state.withLock { $0.connection = db }
            }
            if state.withLock({ $0.cancelled }) { throw CancellationError() }
            switch request {
            case .run(let batch):
                for sql in batch {
                    if state.withLock({ $0.cancelled }) { throw CancellationError() }
                    reply.results += try db.execute(sql, limit: 1000)
                    // Retain only recent result sets, even for long scripts.
                    if reply.results.count > 12 { reply.results.removeFirst(reply.results.count - 12) }
                }
            case .apply(let statements): try db.apply(statements)
            case .manual(let enabled):
                try db.setManual(enabled)
                state.withLock { $0.manual = enabled }
            case .commit: try db.commit()
            case .rollback: try db.rollback()
            }
        } catch {
            reply.error = error is CancellationError ? L("Cancelled") : error.localizedDescription
        }
        reply.transaction = state.withLock { $0.connection }?.inTransaction ?? false
        reply.manual = state.withLock { $0.manual }
        reply.duration = ProcessInfo.processInfo.systemUptime - start
        return reply
    }

    func cancel() {
        let db = state.withLock { state in
            state.cancelled = true
            return state.connection
        }
        if let db { DispatchQueue.global(qos: .userInitiated).async { db.cancel() } }
    }

    func close() {
        state.withLock { $0.closed = true }
        cancel()
        queue.async { [self] in
            let db = state.withLock { state in
                defer { state.connection = nil }
                return state.connection
            }
            db?.close()
        }
    }
}
