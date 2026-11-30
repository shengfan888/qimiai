import Foundation

/// A host-controlled worker. No work starts at construction; the signed Agent
/// schedules processNext after restoring its account, bookmark and feature gates.
public actor QueueProcessor {
    public typealias Handler = @Sendable (Data) async throws -> Void
    private let store: DurableStore
    private let accountID: String
    private let handlers: [String: Handler]
    private var processing = false
    public init(store: DurableStore, accountID: String, handlers: [String: Handler]) { self.store = store; self.accountID = accountID; self.handlers = handlers }
    @discardableResult
    public func processNext() async throws -> Bool {
        guard !processing else { return false }; processing = true; defer { processing = false }
        guard let item = try store.lease(accountID: accountID), let token = item.leaseToken else { return false }
        guard let handler = handlers[item.kind] else { try store.requireReconciliation(id: item.id, token: token); throw WorkbenchError.unavailable("No native handler for persisted queue kind") }
        let store = store
        let heartbeat = Task {
            while !Task.isCancelled {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                try store.renew(id: item.id, token: token, until: Date().addingTimeInterval(120))
            }
        }
        defer { heartbeat.cancel() }
        do {
            try await handler(item.payload)
            try store.finish(id: item.id, token: token)
        } catch {
            if case WorkbenchError.http(let status, _) = error, (400..<500).contains(status), ![408, 425, 429].contains(status) {
                try store.requireReconciliation(id: item.id, token: token)
            } else if case WorkbenchError.conflict = error {
                try store.requireReconciliation(id: item.id, token: token)
            } else if case WorkbenchError.invalid = error {
                try store.requireReconciliation(id: item.id, token: token)
            } else if case WorkbenchError.permission = error {
                try store.requireReconciliation(id: item.id, token: token)
            } else {
                try store.fail(id: item.id, token: token, outcomeKnownNotApplied: false)
            }
            throw error
        }
        return true
    }
}
