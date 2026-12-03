import Foundation

/// Device-bound incremental history outbox. The public name remains compatible with
/// existing callers; only a pre-upgrade pending request still uses the snapshot API.
public actor ConversationSnapshotSync {
    private let client: BackendClient
    private let catalog: ConversationCatalog
    private let store: DurableStore
    private let namespace: String
    private let legacyNamespace: String
    private var running = false

    public init(client: BackendClient, catalog: ConversationCatalog, store: DurableStore) {
        self.client = client; self.catalog = catalog; self.store = store
        let scope = client.accountID + ":" + catalog.scopeID
        namespace = "agent-turn-outbox:" + scope
        legacyNamespace = "agent-snapshot-outbox:" + scope
    }

    public func synchronize() async throws {
        guard !running else { return }
        running = true; defer { running = false }
        let expectedScope = try JSONEncoder().encode([client.accountID, client.deviceID]).base64EncodedString()
        guard catalog.accountID == client.accountID || catalog.namespace == "conversations:" + expectedScope else {
            throw WorkbenchError.permission("会话与当前账号不一致，未同步本机资料")
        }
        var firstFailure: Error?
        for record in try catalog.all() where record.cloudSyncEnabled != false {
            do { try await synchronize(record.id) }
            catch {
                if case WorkbenchError.http(let status, _) = error, status == 401 { throw error }
                if firstFailure == nil { firstFailure = error }
            }
        }
        if let firstFailure { throw firstFailure }
    }

    private func synchronize(_ id: String) async throws {
        guard try catalog.record(id)?.cloudSyncEnabled != false else { return }
        try await migrateLegacy(id)
        // An unknown outcome is retried before reading or validating newer local data.
        if let pending = try checkpoint(id).pending { try await deliver(id, pending) }
        guard let before = try catalog.record(id), before.options != nil, before.tool != "shell",
              let bytes = try catalog.messageData(id), let after = try catalog.record(id) else { return }
        let document = try JSONDecoder().decode(ConversationSyncDocument.self, from: bytes)
        let stable = before == after && after.state != .running
        // Bound work per pass so one large history cannot monopolize background sync.
        // Remaining messages are picked up from the durable cursor on the next pass.
        for _ in 0..<8 {
            guard try catalog.record(id)?.cloudSyncEnabled != false else { return }
            let basis = try checkpoint(id)
            if let pending = basis.pending { try await deliver(id, pending); continue }
            // Hashing and JSON sizing must not hold the store's writer lock used by
            // local chat saves. Only the small durable enqueue/ack steps are atomic.
            guard let candidate = try ConversationTurnPlanner.next(record: after, document: document,
                state: basis, stable: stable) else { return }
            let pending: ConversationTurnPending? = try store.transaction {
                var state = try checkpoint(id)
                if let pending = state.pending { return pending }
                guard state.sequence == basis.sequence else { return nil }
                state.pending = candidate
                try store.put(state, namespace: namespace, key: id)
                return candidate
            }
            if let pending { try await deliver(id, pending) }
        }
    }

    private func checkpoint(_ id: String) throws -> ConversationTurnCheckpoint {
        try store.get(ConversationTurnCheckpoint.self, namespace: namespace, key: id) ?? .init()
    }

    private func deliver(_ id: String, _ pending: ConversationTurnPending) async throws {
        if let rejection = pending.rejection { throw rejection.error }
        do {
            // Send the stored bytes directly; neither dictionary order nor future
            // encoder changes may alter an unknown request's idempotency fingerprint.
            guard pending.encodedBody.count <= ConversationTurnPlanner.maximumBodyBytes,
                  (try? JSONDecoder().decode(JSONValue.self, from: pending.encodedBody)) == pending.payload else {
                throw WorkbenchError.conflict("增量待发送字节发生变化；原请求和本机历史仍保留")
            }
            let response = try await client.request(JSONValue.self, method: "POST",
                path: ["agent-sessions", id, "turns"], encodedBody: pending.encodedBody, idempotencyKey: pending.key).value
            guard response.object?["accepted_sync_sequence"]?.integer == pending.sequence,
                  let session = response.object?["session"] else {
                throw WorkbenchError.conflict("云端增量确认序号不一致；待同步内容仍保留")
            }
            try validate(session, id: id, sequence: pending.sequence)
            try store.transaction {
                var current = try checkpoint(id)
                guard current.pending?.key == pending.key else { return }
                try current.accept(pending)
                try store.put(current, namespace: namespace, key: id)
            }
        } catch {
            if let rejection = ConversationSyncRejection.permanent(error) {
                try store.transaction {
                    var current = try checkpoint(id)
                    if current.pending?.key == pending.key {
                        current.pending?.rejection = rejection
                        try store.put(current, namespace: namespace, key: id)
                    }
                }
            }
            throw error
        }
    }

    private func migrateLegacy(_ id: String) async throws {
        if try store.get(ConversationTurnCheckpoint.self, namespace: namespace, key: id) != nil { return }
        if let rejection = try store.get(ConversationSyncRejection.self,
            namespace: namespace + ":legacy-conflicts", key: id) { throw rejection.error }
        guard var legacy = try store.get(ConversationLegacyCheckpoint.self, namespace: legacyNamespace, key: id) else { return }
        if !legacy.delivered {
            do {
                let response = try await client.request(JSONValue.self, method: "PUT",
                    path: ["agent-sessions", id, "snapshot"], body: legacy.payload,
                    idempotencyKey: legacy.key).value
                try validate(response, id: id, sequence: legacy.sequence)
                legacy.delivered = true
                try store.put(legacy, namespace: legacyNamespace, key: id)
            } catch {
                // Old clients did not preserve ordered wire bytes. A legacy 409 is a
                // real reconciliation conflict, never permission to invent a new key.
                if let rejection = ConversationSyncRejection.permanent(error) {
                    try store.put(rejection, namespace: namespace + ":legacy-conflicts", key: id)
                }
                throw error
            }
        }
        let migrated = try ConversationTurnCheckpoint(legacy: legacy)
        try store.transaction {
            if try store.get(ConversationTurnCheckpoint.self, namespace: namespace, key: id) == nil {
                try store.put(migrated, namespace: namespace, key: id)
            }
        }
        // Keep legacy payloads, blocked markers and conflict archives for recovery.
    }

    private func validate(_ value: JSONValue, id: String, sequence: Int64) throws {
        let session = value.object
        guard session?["id"]?.string?.lowercased() == id.lowercased(),
              session?["sync_sequence"]?.integer == sequence,
              session?["owner_id"]?.string?.lowercased() == client.accountID.lowercased(),
              session?["device_id"]?.string?.lowercased() == client.deviceID.lowercased() else {
            throw WorkbenchError.conflict("云端确认与当前会话、账号、设备或序号不一致；本地记录和原请求仍保留")
        }
    }
}
