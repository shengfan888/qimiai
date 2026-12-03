import Foundation

public actor LocalMaterialSync {
    private struct Pending: Codable {
        let material: LocalMaterial
        let createKey: String
        let editKey: String
        let assignKey: String
        var createBody: Data?
        var editBody: Data?
        var assignBody: Data?
        var staged: StagedFile?
        var uploadedVersion: JSONValue?
        var cloudID: String?
        var cloudRevision: Int?
        var created: Bool
        var edited: Bool
        var assigned: Bool
        var attempts: Int?
        var retryAfter: Date?
    }
    private static func isPermanentFailure(_ error: Error) -> Bool {
        switch error {
        case WorkbenchError.http(let status, let code):
            guard (400..<500).contains(status) else { return false }
            if [401, 408, 425, 429].contains(status) { return false }
            if ["transaction_conflict", "idempotency_in_flight"].contains(code) { return false }
            return true
        case WorkbenchError.invalid:
            return true
        default:
            return false
        }
    }
    private static func stableEncode(_ value: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
    private let catalog: LocalMaterialCatalog
    private let client: BackendClient
    private let upload: UploadPipeline
    private var running = false
    public init(catalog: LocalMaterialCatalog, client: BackendClient, allowedObjectHosts: Set<String>, allowLoopbackHTTP: Bool) {
        self.catalog = catalog; self.client = client
        upload = UploadPipeline(client: client, store: catalog.store, accountID: client.accountID, allowedObjectHosts: allowedObjectHosts, allowLoopbackHTTP: allowLoopbackHTTP)
    }
    public func synchronize() async throws {
        guard !running else { return }; running = true; defer { running = false }
        var firstFailure: Error?
        let outboxNS = catalog.namespace + ":outbox"
        let now = Date()
        for material in try catalog.all() where ["pending", "error"].contains(material.syncState) && material.kind != "capture" && material.syncBlocked != true {
            if let existing = try catalog.store.get(Pending.self, namespace: outboxNS, key: material.id),
               let retryAfter = existing.retryAfter, retryAfter > now {
                continue
            }
            do { try await synchronize(material) }
            catch {
                let permanent = Self.isPermanentFailure(error)
                try catalog.store.transaction {
                    var current = try catalog.record(material.id)
                    if current.revision == material.revision {
                        current.syncState = "error"
                        if permanent { current.syncBlocked = true }
                        try catalog.store.put(current, namespace: catalog.namespace, key: current.id)
                        if current.syncBlocked == true {
                            try catalog.store.put(material.revision, namespace: catalog.namespace + ":outbox:blocked", key: material.id)
                        } else if var pending = try catalog.store.get(Pending.self, namespace: outboxNS, key: material.id) {
                            let tries = (pending.attempts ?? 0) + 1
                            pending.attempts = tries
                            let delay = min(300.0, pow(2.0, Double(min(tries, 8))))
                            pending.retryAfter = Date().addingTimeInterval(delay)
                            try catalog.store.put(pending, namespace: outboxNS, key: material.id)
                        }
                    }
                }
                if case WorkbenchError.http(let status, _) = error, status == 401 { throw error }
                if firstFailure == nil { firstFailure = error }
            }
        }
        if let firstFailure { throw firstFailure }
    }
    private func synchronize(_ material: LocalMaterial) async throws {
        let namespace = catalog.namespace + ":outbox"
        if material.kind == "note", try String(contentsOf: catalog.url(material), encoding: .utf8).count > 100_000 {
            throw WorkbenchError.invalid("笔记超过云端 100000 字符上限，完整内容仍保存在本机")
        }
        var pending = try catalog.store.get(Pending.self, namespace: namespace, key: material.id)
        if let rejected = pending, rejected.material.revision != material.revision, rejected.material.syncBlocked != true,
           let recorded = try catalog.store.get(Int.self, namespace: namespace + ":blocked", key: material.id), recorded == rejected.material.revision {
            try catalog.store.put(rejected, namespace: namespace + ":conflicts", key: material.id + ":" + String(rejected.material.revision))
            // Carry forward confirmed create/edit stages; only the new local revision's
            // remaining changes may receive a new request key.
            var latest = material; latest.cloudID = rejected.cloudID ?? material.cloudID; latest.cloudRevision = rejected.cloudRevision ?? material.cloudRevision
            pending = Pending(material: latest, createKey: Identifiers.uuid7(), editKey: Identifiers.uuid7(), assignKey: Identifiers.uuid7(), cloudID: latest.cloudID, cloudRevision: latest.cloudRevision, created: latest.cloudID != nil, edited: false, assigned: false)
            try catalog.store.put(pending!, namespace: namespace, key: material.id)
        }
        if pending == nil {
            pending = Pending(material: material, createKey: Identifiers.uuid7(), editKey: Identifiers.uuid7(), assignKey: Identifiers.uuid7(), cloudID: material.cloudID, cloudRevision: material.cloudRevision, created: material.cloudID != nil, edited: false, assigned: false)
            try catalog.store.put(pending!, namespace: namespace, key: material.id)
        }
        var value = pending!
        let snapshot = value.material
        func persist() throws { try catalog.store.put(value, namespace: namespace, key: material.id) }
        var note: String?
        if snapshot.kind == "note" {
            note = try String(contentsOf: catalog.url(snapshot), encoding: .utf8)
            guard (note?.count ?? 0) <= 100_000 else { throw WorkbenchError.unavailable("笔记超过云端 100000 字符上限，完整内容仍保存在本机") }
        }
        if !value.created {
            let wireBytes: Data
            if let savedBytes = value.createBody {
                wireBytes = savedBytes
            } else {
                var body: [String: JSONValue] = ["title": .string(String(snapshot.title.prefix(255))), "source_kind": .string(snapshot.kind == "note" ? "manual_chat" : "manual_upload"), "source_reference": .string("local:" + snapshot.id), "source_time": .string(ISO8601DateFormatter().string(from: snapshot.createdAt)), "completeness": .string("complete")]
                var metadata: [String: JSONValue] = ["local_material_id": .string(snapshot.id)]
                if let source = snapshot.sourceReference { metadata["source_reference"] = .string(source) }
                if let source = snapshot.sourceURL { metadata["source_url"] = .string(source) }
                if let note { metadata["note"] = .string(note) }
                body["metadata"] = .object(metadata)
                if snapshot.kind == "file" {
                    if value.staged == nil {
                        value.staged = try StableStaging.stage(root: catalog.directory, relativePath: snapshot.storageName, stagingDirectory: catalog.directory.appendingPathComponent("staging"), maximumBytes: 512 * 1024 * 1024); try persist()
                    }
                    let uploaded: JSONValue
                    if let version = value.uploadedVersion { uploaded = version }
                    else { uploaded = try await upload.upload(value.staged!, to: UploadDestination(mediaType: snapshot.mimeType)); value.uploadedVersion = uploaded; try persist() }
                    try catalog.store.transaction {
                        var current = try catalog.record(material.id); current.cloudVersion = uploaded
                        try catalog.store.put(current, namespace: catalog.namespace, key: current.id)
                    }
                    guard let versionID = uploaded.object?["id"]?.string else { throw WorkbenchError.invalid("Missing uploaded version") }
                    body["asset_version_id"] = .string(versionID)
                }
                wireBytes = try Self.stableEncode(.object(body))
                value.createBody = wireBytes; try persist()
            }
            let response = try await client.request(JSONValue.self, method: "POST", path: ["inbox"], encodedBody: wireBytes, idempotencyKey: value.createKey).value
            guard let id = response.object?["id"]?.string, let revision = response.object?["revision"]?.integer else { throw WorkbenchError.invalid("Inbox response") }
            value.cloudID = id; value.cloudRevision = Int(revision); value.created = true; value.edited = true; value.attempts = 0; value.retryAfter = nil; try persist()
        }
        guard let cloudID = value.cloudID, let cloudRevision = value.cloudRevision else { throw WorkbenchError.invalid("Missing material cloud checkpoint") }
        if !value.edited {
            let wireBytes: Data
            if let savedBytes = value.editBody {
                wireBytes = savedBytes
            } else {
                var body: [String: JSONValue] = ["title": .string(String(snapshot.title.prefix(255)))]
                if let note { body["note"] = .string(note) }
                wireBytes = try Self.stableEncode(.object(body))
                value.editBody = wireBytes; try persist()
            }
            let response = try await client.request(JSONValue.self, method: "PATCH", path: ["inbox", cloudID], encodedBody: wireBytes, idempotencyKey: value.editKey, ifMatch: String(cloudRevision)).value
            guard let revision = response.object?["revision"]?.integer else { throw WorkbenchError.invalid("Inbox edit response") }
            value.cloudRevision = Int(revision); value.edited = true; value.attempts = 0; value.retryAfter = nil; try persist()
        }
        if !value.assigned {
            let wireBytes: Data
            if let savedBytes = value.assignBody {
                wireBytes = savedBytes
            } else {
                wireBytes = try Self.stableEncode(.object(["project_id": snapshot.projectID.map(JSONValue.string) ?? .null]))
                value.assignBody = wireBytes; try persist()
            }
            let response = try await client.request(JSONValue.self, method: "POST", path: ["inbox", cloudID, "assign"], encodedBody: wireBytes, idempotencyKey: value.assignKey, ifMatch: String(value.cloudRevision!)).value
            guard let revision = response.object?["revision"]?.integer else { throw WorkbenchError.invalid("Inbox assignment response") }
            value.cloudRevision = Int(revision); value.assigned = true; value.attempts = 0; value.retryAfter = nil; try persist()
        }
        try catalog.store.transaction {
            var current = try catalog.record(material.id)
            current.cloudID = cloudID; current.cloudRevision = value.cloudRevision
            current.syncState = current.revision == snapshot.revision ? "synced" : "pending"
            try catalog.store.put(current, namespace: catalog.namespace, key: current.id)
            try catalog.store.removeDocument(namespace: namespace, key: material.id)
        }
    }
}
