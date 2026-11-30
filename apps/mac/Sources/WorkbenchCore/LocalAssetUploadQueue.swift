import Foundation

/// Explicit project uploads are distinct from private inbox capture. The destination
/// is fixed alongside staged bytes before any network request or revision mutation.
public actor LocalAssetUploadQueue {
    private struct Job: Codable {
        let id: String
        let staged: StagedFile
        let destination: UploadDestination
        let createdAt: Date
        var state: String
        var version: JSONValue?
        var error: String?
    }
    private let staging: LocalMaterialCatalog
    private let store: DurableStore
    private let namespace: String
    private let upload: UploadPipeline
    private var running = false
    public init(catalog: LocalMaterialCatalog, client: BackendClient, allowedObjectHosts: Set<String>, allowLoopbackHTTP: Bool) throws {
        self.store = catalog.store; namespace = catalog.namespace + ":explicit-uploads"
        staging = try LocalMaterialCatalog(store: catalog.store, directory: catalog.directory.appendingPathComponent("explicit-uploads"), scope: namespace, cloudScope: false)
        upload = UploadPipeline(client: client, store: catalog.store, accountID: client.accountID, allowedObjectHosts: allowedObjectHosts, allowLoopbackHTTP: allowLoopbackHTTP)
    }
    public func enqueue(source: URL, destination: UploadDestination) throws -> JSONValue {
        if let id = destination.projectID { try Identifiers.requireUUID7(id) }
        if let id = destination.assetID { try Identifiers.requireUUID7(id) }
        if let id = destination.baseVersionID { try Identifiers.requireUUID7(id) }
        if let revision = destination.assetRevision, revision < 1 { throw WorkbenchError.invalid("Asset revision") }
        let material = try staging.importFile(source, mimeType: destination.mediaType, projectID: destination.projectID)
        let file = try StableStaging.stage(root: staging.directory, relativePath: material.storageName, stagingDirectory: staging.directory.appendingPathComponent("bytes"), maximumBytes: 512 * 1024 * 1024)
        let job = Job(id: Identifiers.uuid7(), staged: file, destination: destination, createdAt: Date(), state: "pending")
        try store.put(job, namespace: namespace, key: job.id)
        return output(job)
    }
    public func read(_ id: String) throws -> JSONValue {
        try Identifiers.requireUUID7(id)
        guard let job = try store.get(Job.self, namespace: namespace, key: id) else { throw WorkbenchError.permission("上传不属于当前工作区") }
        return output(job)
    }
    public func all() throws -> JSONValue {
        .object(["items": .array(try store.all(Job.self, namespace: namespace).sorted { $0.createdAt > $1.createdAt }.map(output))])
    }
    private func output(_ job: Job) -> JSONValue {
        var fields: [String: JSONValue] = ["id": .string(job.id), "state": .string(job.state), "fileName": .string(job.staged.relativePath.split(separator: "/").last.map(String.init) ?? "资料"), "createdAt": .string(ISO8601DateFormatter().string(from: job.createdAt)), "audience": .string(job.destination.audience)]
        if let project = job.destination.projectID { fields["projectID"] = .string(project) }
        if let asset = job.destination.assetID { fields["assetID"] = .string(asset) }
        if let version = job.version { fields["version"] = version }
        if let error = job.error { fields["error"] = .string(error) }
        return .object(fields)
    }
    public func synchronize() async throws {
        guard !running else { return }; running = true; defer { running = false }
        var firstFailure: Error?
        for var job in try store.all(Job.self, namespace: namespace).filter({ $0.state == "pending" }) {
            do {
                job.version = try await upload.upload(job.staged, to: job.destination); job.state = "uploaded"; job.error = nil
                try store.put(job, namespace: namespace, key: job.id)
            } catch {
                switch error {
                case WorkbenchError.http(let status, let code):
                    job.error = "HTTP \(status) · \(code)"
                    if (400..<500).contains(status) { job.state = "error" }
                    try store.put(job, namespace: namespace, key: job.id)
                    if status == 401 { throw error }
                case WorkbenchError.conflict, WorkbenchError.invalid:
                    job.error = "上传内容或目标版本需要重新核对，已保存本地副本。"; job.state = "error"; try store.put(job, namespace: namespace, key: job.id)
                default:
                    // Unknown outcomes retain the exact staged destination and pipeline
                    // checkpoint for idempotent reconciliation, never open a new picker.
                    job.error = "已保存待上传任务，连接恢复后继续核对。"; try store.put(job, namespace: namespace, key: job.id)
                }
                if firstFailure == nil { firstFailure = error }
            }
        }
        if let firstFailure { throw firstFailure }
    }
}
