import Foundation
import CryptoKit

public struct CapturedMaterialAssignment: Codable, Sendable {
    public let sourceID: String
    public let projectID: String?
    public let syncState: String
    public let cloudInboxID: String?
    public let errorCode: String?
    public let revision: Int
}

/// Only an explicit project choice creates a job. Local originals never enter an
/// account queue; a new private account copy uses the existing recording pipeline.
public actor CapturedMaterialSync {
    private struct Job: Codable {
        let sourceID: String
        let accountID: String
        let deviceID: String
        let copyID: String?
        var exportedDirectory: URL?
        var exportFingerprint: String?
        var projectID: String?
        var revision: Int
        var syncState: String
        var cloudSessionID: String?
        var cloudInboxID: String?
        var errorCode: String?
        var inboxKey: String
        var assignmentKey: String
        var assignmentRevision: String?
    }
    private let client: BackendClient
    private let store: DurableStore
    private let namespace: String
    private let journal: RecordingJournal
    private let pipeline: RecordingUploadPipeline
    private var running = false
    private var processingSourceID: String?

    public init(client: BackendClient, store: DurableStore, directory: URL,
                allowedObjectHosts: Set<String>, allowLoopbackHTTP: Bool = false,
                objectTransport: BackendClient.Transport? = nil) throws {
        try Identifiers.requireUUID7(client.accountID)
        try Identifiers.requireUUID7(client.deviceID)
        self.client = client; self.store = store
        let identity = client.accountID + ":" + client.deviceID
        namespace = "captured-material-assignments:" + identity
        let scope = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        journal = try RecordingJournal(store: store, directory: directory.appendingPathComponent(scope).appendingPathComponent("recordings"))
        let upload = UploadPipeline(client: client, store: store, accountID: client.accountID,
                                    allowedObjectHosts: allowedObjectHosts, allowLoopbackHTTP: allowLoopbackHTTP,
                                    objectTransport: objectTransport)
        pipeline = RecordingUploadPipeline(client: client, journal: journal, upload: upload)
    }
    private func read(_ sourceID: String) throws -> Job? {
        try Identifiers.requireUUID7(sourceID)
        let job = try store.get(Job.self, namespace: namespace, key: sourceID)
        guard job == nil || (job?.accountID == client.accountID && job?.deviceID == client.deviceID) else { throw WorkbenchError.permission("Capture assignment account or device changed") }
        return job
    }
    private func save(_ job: Job) throws {
        guard job.accountID == client.accountID, job.deviceID == client.deviceID else { throw WorkbenchError.permission("Capture assignment account or device changed") }
        try store.put(job, namespace: namespace, key: job.sourceID)
    }
    private func output(_ job: Job) -> CapturedMaterialAssignment {
        CapturedMaterialAssignment(sourceID: job.sourceID, projectID: job.projectID, syncState: job.syncState,
                                   cloudInboxID: job.cloudInboxID, errorCode: job.errorCode, revision: job.revision)
    }
    public func assignment(sourceID: String) throws -> CapturedMaterialAssignment? { try read(sourceID).map(output) }
    public func pendingExports() throws -> [String] {
        try store.all(Job.self, namespace: namespace).filter {
            $0.accountID == client.accountID && $0.deviceID == client.deviceID && $0.syncState == "pending" && $0.copyID != nil
                && $0.exportedDirectory == nil && $0.projectID != nil
        }.map(\.sourceID)
    }
    @discardableResult public func enqueue(sourceID: String, cloudSessionID: String?, exportedDirectory: URL?,
                                          projectID: String?, expectedRevision: Int? = nil, localOnly: Bool = true) throws -> CapturedMaterialAssignment {
        try Identifiers.requireUUID7(sourceID)
        if let projectID { try Identifiers.requireUUID7(projectID) }
        if let cloudSessionID { try Identifiers.requireUUID7(cloudSessionID) }
        guard processingSourceID != sourceID else { throw WorkbenchError.conflict("这份录制正在同步，请完成后再修改项目") }
        var job: Job
        if let existing = try read(sourceID) {
            guard expectedRevision == existing.revision else { throw WorkbenchError.conflict("录制归属已更新，请刷新后重新选择") }
            job = existing; job.revision += 1
            if job.copyID == nil, job.cloudSessionID == nil { job.cloudSessionID = cloudSessionID }
            // Reconcile a mapping created before an interrupted upload response.
            if job.cloudSessionID == nil, let copyID = job.copyID {
                job.cloudSessionID = try RecordingUploadPipeline.serverSessionID(store: store, ownerID: client.accountID, sessionID: copyID)
            }
        } else {
            guard expectedRevision == nil || expectedRevision == 1 else { throw WorkbenchError.conflict("录制归属版本不符") }
            if projectID == nil, cloudSessionID == nil {
                return CapturedMaterialAssignment(sourceID: sourceID, projectID: nil, syncState: "local", cloudInboxID: nil, errorCode: nil, revision: 1)
            }
            job = Job(sourceID: sourceID, accountID: client.accountID, deviceID: client.deviceID,
                      copyID: cloudSessionID == nil && localOnly ? Identifiers.uuid7() : nil,
                      projectID: projectID, revision: 2, syncState: "pending", cloudSessionID: cloudSessionID,
                      inboxKey: Identifiers.uuid7(), assignmentKey: Identifiers.uuid7())
        }
        job.projectID = projectID; job.errorCode = nil
        job.syncState = projectID == nil && job.cloudSessionID == nil && job.cloudInboxID == nil ? "local" : "pending"
        job.assignmentKey = Identifiers.uuid7(); job.assignmentRevision = nil
        try save(job) // The choice and copy ID precede export, byte copying and network I/O.
        if let exportedDirectory, job.copyID != nil { return try provideExport(sourceID: sourceID, exportedDirectory: exportedDirectory) }
        return output(job)
    }
    @discardableResult public func provideCloudMapping(sourceID: String, cloudSessionID: String) throws -> CapturedMaterialAssignment? {
        try Identifiers.requireUUID7(cloudSessionID)
        guard var job = try read(sourceID) else { return nil }
        guard job.copyID == nil, processingSourceID != sourceID else { return output(job) }
        if let prior = job.cloudSessionID, prior != cloudSessionID { throw WorkbenchError.conflict("Capture source mapping changed") }
        job.cloudSessionID = cloudSessionID; try save(job); return output(job)
    }
    @discardableResult public func provideExport(sourceID: String, exportedDirectory: URL) throws -> CapturedMaterialAssignment {
        guard processingSourceID != sourceID else { throw WorkbenchError.conflict("Capture copy is already synchronizing") }
        guard var job = try read(sourceID), job.copyID != nil else { throw WorkbenchError.permission("No pending capture copy for this account") }
        guard job.syncState == "pending", job.projectID != nil else { return output(job) }
        let directory = exportedDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let (_, fingerprint) = try RecordingJournal.readExport(directory, sourceID: sourceID)
        if let prior = job.exportFingerprint, prior != fingerprint { throw WorkbenchError.conflict("录制导出与已保存的副本计划不一致") }
        job.exportedDirectory = directory; job.exportFingerprint = fingerprint
        try save(job); return output(job)
    }
    public func synchronize() async throws {
        guard !running else { return }; running = true; defer { running = false; processingSourceID = nil }
        var firstFailure: Error?
        for saved in try store.all(Job.self, namespace: namespace).filter({ $0.syncState == "pending" }) {
            guard var job = try read(saved.sourceID), job.syncState == "pending" else { continue }
            if job.copyID == nil && job.cloudSessionID == nil { continue }
            if job.copyID != nil && job.exportedDirectory == nil && job.cloudSessionID == nil { continue }
            processingSourceID = job.sourceID
            do {
                if let copyID = job.copyID, let folder = job.exportedDirectory, let fingerprint = job.exportFingerprint {
                    // Copying and all network work resume the same durable plan/keys.
                    let copy = try journal.importAccountCopy(from: folder, sourceID: job.sourceID, fingerprint: fingerprint,
                                                             ownerID: client.accountID, copyID: copyID)
                    for segment in copy.segments where segment.state == .sealed || segment.state == .cloudConfirmed {
                        try await pipeline.uploadSegment(sessionID: copyID, segmentID: segment.id)
                    }
                    try await pipeline.synchronizeMetadata(sessionID: copyID)
                    job.cloudSessionID = try RecordingUploadPipeline.serverSessionID(store: store, ownerID: client.accountID, sessionID: copyID)
                    try save(job)
                }
                guard let sessionID = job.cloudSessionID else { throw WorkbenchError.unavailable("Capture copy has not reached cloud storage") }
                // This read verifies current server ownership even for supplied mappings.
                let capture = try await client.request(JSONValue.self, path: ["capture", "sessions", sessionID]).value
                guard capture.object?["id"]?.string == sessionID else { throw WorkbenchError.conflict("Capture cloud acknowledgement differs") }
                if job.cloudInboxID == nil {
                    let inbox = try await client.request(JSONValue.self, method: "POST", path: ["inbox"],
                        body: .object(["title": .string("Recording \(job.sourceID)"), "source_kind": .string("capture"),
                                       "capture_session_id": .string(sessionID), "source_reference": .string("fde-local-capture:" + job.sourceID)]),
                        idempotencyKey: job.inboxKey).value
                    guard inbox.object?["owner_id"]?.string == client.accountID,
                          inbox.object?["capture_session_id"]?.string == sessionID else { throw WorkbenchError.conflict("Capture inbox acknowledgement differs") }
                    job.cloudInboxID = try inbox.requiredString("id"); try save(job)
                }
                let inboxID = job.cloudInboxID!
                if job.assignmentRevision == nil {
                    let latest = try await client.request(JSONValue.self, path: ["inbox", inboxID]).value
                    guard latest.object?["owner_id"]?.string == client.accountID,
                          latest.object?["capture_session_id"]?.string == sessionID else { throw WorkbenchError.permission("Capture inbox owner changed") }
                    job.assignmentRevision = String(try latest.requiredInteger("revision")); try save(job)
                }
                let result = try await client.request(JSONValue.self, method: "POST", path: ["inbox", inboxID, "assign"],
                    body: .object(["project_id": job.projectID.map(JSONValue.string) ?? .null]),
                    idempotencyKey: job.assignmentKey, ifMatch: job.assignmentRevision).value
                let projects = Set((result.object?["project_ids"]?.array ?? []).compactMap(\.string))
                guard result.object?["id"]?.string == inboxID, result.object?["owner_id"]?.string == client.accountID,
                      result.object?["capture_session_id"]?.string == sessionID,
                      projects == Set(job.projectID.map { [$0] } ?? []) else { throw WorkbenchError.conflict("Capture project acknowledgement differs") }
                // An idempotent assignment receipt may predate later segment
                // confirmations; only a fresh read can establish current completion.
                let confirmed = try await client.request(JSONValue.self, path: ["inbox", inboxID]).value
                guard confirmed.object?["owner_id"]?.string == client.accountID,
                      confirmed.object?["capture_session_id"]?.string == sessionID,
                      Set((confirmed.object?["project_ids"]?.array ?? []).compactMap(\.string)) == projects else { throw WorkbenchError.conflict("Capture assignment changed while synchronizing") }
                guard capture.object?["state"]?.string == "stopped",
                      ["complete", "partial"].contains(confirmed.object?["completeness"]?.string ?? "unknown") else { throw WorkbenchError.unavailable("Capture bytes or gaps still await cloud confirmation") }
                job.syncState = "synced"; job.errorCode = nil; try save(job)
            } catch {
                job.errorCode = failureCode(error)
                if case WorkbenchError.http(let status, _) = error {
                    if (400..<500).contains(status), ![408, 425, 429].contains(status) { job.syncState = "error" }
                } else if case WorkbenchError.conflict = error { job.syncState = "error" }
                else if case WorkbenchError.invalid = error { job.syncState = "error" }
                else if case WorkbenchError.permission = error { job.syncState = "error" }
                try save(job)
                if case WorkbenchError.http(401, _) = error { throw error }
                firstFailure = firstFailure ?? error
            }
            processingSourceID = nil
        }
        if let firstFailure { throw firstFailure }
    }
    private func failureCode(_ error: Error) -> String {
        if case WorkbenchError.http(let status, let code) = error { return "http_\(status):\(code)" }
        if case WorkbenchError.invalid(let detail) = error { return detail }
        if case WorkbenchError.permission(let detail) = error { return detail }
        if case WorkbenchError.conflict(let detail) = error { return detail }
        return "capture_sync_pending"
    }
}
