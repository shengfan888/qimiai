import Foundation

/// A revocation gate shared by every worker, independent of the credential backend.
/// Clearing credentials never deletes the account's unconfirmed local materials.
public final class AccountSession: @unchecked Sendable {
    public let accountID: String
    public let deviceID: String
    private let store: DurableStore
    private let load: @Sendable () throws -> DeviceCredential
    private let clear: @Sendable () throws -> Void
    private let lock = NSLock()
    private var stopped = false
    private var deactivation: Task<Void, Error>?
    private var callbacks: [@Sendable () async -> Void] = []
    public init(credential: DeviceCredential, store: DurableStore, load: @escaping @Sendable () throws -> DeviceCredential, clear: @escaping @Sendable () throws -> Void) {
        accountID = credential.accountID; deviceID = credential.deviceID; self.store = store; self.load = load; self.clear = clear
    }
    public func credential() throws -> DeviceCredential {
        lock.lock(); let stopped = self.stopped; lock.unlock()
        guard !stopped, try store.accountIsActive(accountID) else { throw WorkbenchError.permission("Account suspended; explicit device enrollment required") }
        let value = try load()
        guard value.accountID == accountID, value.deviceID == deviceID, value.expiresAt > Date() else { throw WorkbenchError.permission("Account/device credential changed or expired") }
        return value
    }
    public func onDeactivate(_ callback: @escaping @Sendable () async -> Void) { lock.lock(); callbacks.append(callback); lock.unlock() }
    private func deactivationTask(reason: String) -> Task<Void, Error> {
        lock.lock(); defer { lock.unlock() }
        if let deactivation { return deactivation }
        stopped = true
        let work = callbacks, store = store, accountID = accountID, clear = clear
        let task = Task<Void, Error> {
            let persistence = Result { try store.suspendAccount(accountID, reason: reason) }
            // Remove this credential before callbacks can complete and permit a
            // new enrollment; a late response never clears a newer credential.
            let removal = Result { try clear() }
            for callback in work { await callback() }
            try persistence.get(); try removal.get()
        }
        deactivation = task; return task
    }
    public func deactivate(reason: String) async throws {
        try await deactivationTask(reason: reason).value
    }
    public func verify(with client: BackendClient) async throws {
        _ = try credential()
        _ = try await client.request(JSONValue.self, path: ["auth", "me"])
    }
    /// Caller supplies the listed revision. This is an explicit device-revocation action.
    public func revokeCurrentDevice(client: BackendClient, revision: Int, key: String) async throws {
        try store.put(["key": key, "revision": String(revision)], namespace: "device-revocations:\(accountID)", key: deviceID)
        do { _ = try await client.request(JSONValue.self, method: "DELETE", path: ["devices", deviceID], idempotencyKey: key, ifMatch: String(revision)) }
        catch WorkbenchError.unknownOutcome {
            try await deactivate(reason: "device_revocation_unconfirmed")
            throw WorkbenchError.unknownOutcome("Device revocation unconfirmed; local session stopped")
        }
        try await deactivate(reason: "device_revoked")
    }
}

extension JSONValue {
    func requiredString(_ key: String) throws -> String {
        guard let value = object?[key]?.string, !value.isEmpty else { throw WorkbenchError.invalid("Missing response field \(key)") }; return value
    }
    func requiredInteger(_ key: String) throws -> Int64 {
        guard let value = object?[key]?.integer else { throw WorkbenchError.invalid("Missing response integer \(key)") }; return value
    }
}
