import Foundation
import Testing
import CryptoKit
import CSQLite
@testable import WorkbenchCore

private actor WorkflowServer {
    struct Asset: Sendable { var id: String; var path: String; var version: String; var revision: Int64; var bytes: Data }
    struct Upload { var body: JSONValue; var bytes = Data(); var status = "uploading"; var receipt: JSONValue? }
    let account = Identifiers.uuid7(), device = Identifiers.uuid7(), project = Identifiers.uuid7(), root = Identifiers.uuid7()
    var assets: [String: Asset] = [:], versions: [String: Asset] = [:]
    var uploads: [String: Upload] = [:]
    var changes: [JSONValue] = []
    var rootRevision: Int64 = 1
    var snapshots: [String: [JSONValue]] = [:]
    var receipts: [String: (Data, HTTPURLResponse)] = [:]
    var failCommitResponse = false, expireCursor = false, revoked = false
    var sealedSequences: [Int64] = []
    var segments: [String: JSONValue] = [:]
    var requests: [(String, String, JSONValue?)] = []
    var run: JSONValue?
    var observations: [JSONValue] = []
    var captureStops = 0
    var objectFailuresRemaining = 0
    var captureCreates = 0, captureGaps = 0, inboxCreates = 0, inboxAssignments = 0
    var inboxID = Identifiers.uuid7(), inboxCaptureID: String?, inboxProject: String?
    var inboxRevision: Int64 = 1
    var failAssignmentResponse = false
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    func credential() throws -> DeviceCredential { try DeviceCredential(accountID: account, deviceID: device, token: "local-fixture", expiresAt: Date().addingTimeInterval(3600)) }
    func setLostCommit() { failCommitResponse = true }
    func setExpired(_ value: Bool) { expireCursor = value }
    func revoke() { revoked = true }
    func failObjects(_ count: Int) { objectFailuresRemaining = count }
    func loseAssignmentResponse() { failAssignmentResponse = true }
    func captureAssignmentCounters() -> (Int, Int, Int, Int) { (captureCreates, captureGaps, inboxCreates, inboxAssignments) }
    func currentAsset(path: String) -> Asset? { assets.values.first { $0.path == path } }
    func counters() -> (Int, Int, [Int64], Int) { (uploads.count, versions.count, sealedSequences, captureStops) }
    func observedBodies() -> [JSONValue] { observations }
    func object(_ asset: Asset) -> JSONValue { .object(["id": .string(asset.id), "path": .string(asset.path), "current_version_id": .string(asset.version), "revision": .integer(asset.revision)]) }
    func versionObject(_ asset: Asset) -> JSONValue { .object(["id": .string(asset.version), "asset_id": .string(asset.id), "sha256": .string(Self.hash(asset.bytes)), "size": .integer(Int64(asset.bytes.count)), "revision": .integer(1), "asset_revision": .integer(asset.revision)]) }
    @discardableResult func seed(path: String, text: String) -> String {
        let old = assets.values.first { $0.path == path }
        let value = Asset(id: old?.id ?? Identifiers.uuid7(), path: path, version: Identifiers.uuid7(), revision: (old?.revision ?? 0) + 1, bytes: Data(text.utf8))
        assets[value.id] = value; versions[value.version] = value
        changes.append(.object(["position": .integer(Int64(changes.count + 1)), "kind": .string("committed"), "asset_id": .string(value.id), "payload": object(value)])); return value.id
    }
    func erase(_ id: String) {
        guard let value = assets.removeValue(forKey: id) else { return }
        changes.append(.object(["position": .integer(Int64(changes.count + 1)), "kind": .string("deleted"), "asset_id": .string(id), "payload": .object(["path": .string(value.path)])]))
    }
    func makeRun() -> (String, String) {
        let id = Identifiers.uuid7(), binding = Identifiers.uuid7()
        run = .object(["id": .string(id), "project_id": .string(project), "task_id": .string(Identifiers.uuid7()), "owner_id": .string(account), "device_id": .string(device), "binding_id": .string(binding), "provider": .string("local_pty"), "agent": .string("shell"), "state": .string("pending_start"), "revision": .integer(1), "terminal_id": .null, "needs_confirmation": .bool(false), "expires_at": .string(ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600)))])
        return (id, binding)
    }
    func response(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!, method = request.httpMethod ?? "GET", path = url.path
        let body = try request.httpBody.map { try JSONDecoder().decode(JSONValue.self, from: $0) }
        // Object PUT bytes are deliberately handled before JSON decoding below.
        return try await respond(request, method: method, path: path, body: body)
    }
    func transport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.url!.path.hasPrefix("/objects/") {
            if objectFailuresRemaining > 0 { objectFailuresRemaining -= 1; throw URLError(.cannotConnectToHost) }
            let id = request.url!.pathComponents.last!; guard uploads[id] != nil else { throw WorkbenchError.invalid("Fixture object") }
            uploads[id]!.bytes = request.httpBody ?? Data()
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "fixture-etag"])!)
        }
        return try await response(request)
    }
    private func respond(_ request: URLRequest, method: String, path: String, body: JSONValue?) async throws -> (Data, HTTPURLResponse) {
        requests.append((method, path, body))
        func reply(_ value: JSONValue, status: Int = 200) throws -> (Data, HTTPURLResponse) { (try JSONEncoder().encode(value), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: [:])!) }
        if revoked { return try reply(.object(["code": .string("device_invalid")]), status: 401) }
        let cacheKey = method + path + (request.value(forHTTPHeaderField: "Idempotency-Key") ?? "")
        if method != "GET", let receipt = receipts[cacheKey] { return receipt }
        let components = path.split(separator: "/").map(String.init)
        var value: JSONValue = .object([:])
        var status = 200
        if path == "/v1/auth/me" { value = .object(["id": .string(account)]) }
        else if path == "/v1/sync/roots" { value = .object(["id": .string(root), "revision": .integer(rootRevision)]) }
        else if components.starts(with: ["v1", "sync", "roots"]) {
            if components.last == "baseline" {
                rootRevision += 1; let snapshot = Identifiers.uuid7()
                let all = assets.values.sorted { $0.id < $1.id }.map(object); snapshots[snapshot] = all
                value = .object(["snapshot_id": .string(snapshot), "baseline_token": .string("baseline-token"), "cursor": .integer(Int64(changes.count)), "root_revision": .integer(rootRevision), "expires_at": .string(ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))), "items": .array(Array(all.prefix(1))), "next_cursor": all.count > 1 ? all[0].object!["id"]! : .null])
            } else if components.contains("baselines") {
                let after = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first!.value!
                let items = (snapshots[components.last!] ?? []).filter { $0.object!["id"]!.string! > after }
                value = .object(["items": .array(items), "next_cursor": .null])
            } else if ["acknowledge", "cursor"].contains(components.last!) { rootRevision += 1; value = .object(["revision": .integer(rootRevision)]) }
            else { value = .object(["id": .string(root), "revision": .integer(rootRevision)]) }
        } else if components.last == "changes" {
            if expireCursor { return try reply(.object(["code": .string("sync_cursor_expired")]), status: 410) }
            let cursor = Int64(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first!.value!)!
            value = .object(["items": .array(changes.filter { $0.object!["position"]!.integer! > cursor }), "cursor": .integer(Int64(changes.count)), "next_cursor": .null])
        } else if path == "/v1/uploads" {
            let id = Identifiers.uuid7(); uploads[id] = Upload(body: body!)
            value = .object(["id": .string(id), "revision": .integer(1), "part_size": .integer(8_388_608)])
        } else if components.starts(with: ["v1", "uploads"]) {
            let id = components[2]
            guard let upload = uploads[id] else { throw WorkbenchError.invalid("Fixture upload missing") }
            if components.contains("parts") { value = .object(["url": .string("http://127.0.0.1/objects/\(id)"), "method": .string("PUT"), "size": upload.body.object!["size"]!]) }
            else if components.last == "complete" { uploads[id]!.status = "verified" }
            else if components.last == "commit" {
                let assetID = upload.body.object?["asset_id"]?.string ?? Identifiers.uuid7()
                let asset = Asset(id: assetID, path: upload.body.object?["path"]?.string ?? upload.body.object!["filename"]!.string!, version: Identifiers.uuid7(), revision: (assets[assetID]?.revision ?? 0) + 1, bytes: upload.bytes)
                assets[asset.id] = asset; versions[asset.version] = asset; value = versionObject(asset)
                uploads[id]!.status = "committed"; uploads[id]!.receipt = value
                changes.append(.object(["position": .integer(Int64(changes.count + 1)), "kind": .string("committed"), "asset_id": .string(asset.id), "payload": object(asset)]))
            } else { value = .object(["status": .string(upload.status)]) }
        } else if components.starts(with: ["v1", "assets"]) {
            if components.last == "download" {
                guard let version = versions[components[3]] else { throw WorkbenchError.invalid("Fixture version missing") }
                return (version.bytes, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
            } else if components.last == "versions" { value = .object(["items": .array(versions.values.filter { $0.id == components[2] }.map(versionObject)), "next_cursor": .null]) }
            else if let asset = assets[components[2]] { value = object(asset) }
            else { status = 410; value = .object(["code": .string("asset_deleted")]) }
        } else if components.starts(with: ["v1", "capture"]) {
            if components.last == "sessions" { captureCreates += 1; value = .object(["id": .string(Identifiers.uuid7()), "revision": .integer(1)]) }
            else if components.last == "tracks" { value = .object(["id": .string(Identifiers.uuid7()), "revision": .integer(1)]) }
            else if components.last == "segments" {
                let sequence = try body!.requiredInteger("sequence")
                if let last = sealedSequences.last, sequence <= last { return try reply(.object(["code": .string("segment_order")]), status: 409) }
                sealedSequences.append(sequence); let id = Identifiers.uuid7(); segments[id] = body!
                value = .object(["id": .string(id), "revision": .integer(1)])
            } else if components.last == "cloud-confirm" {
                let segment = segments[components[3]]!
                value = .object(["local_cleanup_allowed": .bool(true), "sha256": segment.object!["sha256"]!, "size": segment.object!["size"]!, "asset_version_id": body!.object!["version_id"]!])
            } else if components.last == "stop" { captureStops += 1; value = .object(["revision": .integer(2)]) }
            else if components.last == "gaps" { captureGaps += 1 }
            else { value = .object(["id": .string(components[3]), "revision": .integer(1), "state": .string(captureStops > 0 ? "stopped" : "active")]) }
        } else if components.starts(with: ["v1", "inbox"]) {
            if path == "/v1/inbox" {
                if inboxCaptureID == nil { inboxCreates += 1; inboxCaptureID = body?.object?["capture_session_id"]?.string }
                #expect(inboxCaptureID == body?.object?["capture_session_id"]?.string)
            } else if components.last == "assign" {
                #expect(request.value(forHTTPHeaderField: "If-Match") == String(inboxRevision))
                inboxAssignments += 1; inboxProject = body?.object?["project_id"]?.string; inboxRevision += 1
            }
            value = .object(["id": .string(inboxID), "revision": .integer(inboxRevision), "owner_id": .string(account),
                             "capture_session_id": inboxCaptureID.map(JSONValue.string) ?? .null,
                             "project_ids": .array(inboxProject.map { [.string($0)] } ?? []),
                             "completeness": .string(captureGaps > 0 ? "partial" : captureStops > 0 ? "complete" : "unknown")])
        } else if components.starts(with: ["v1", "executions"]) {
            if components.last == "observations" {
                observations.append(body!); var fields = run!.object!; fields["state"] = body!.object!["state"]!; fields["terminal_id"] = body!.object?["terminal_id"] ?? .null; fields["revision"] = .integer(fields["revision"]!.integer! + 1); run = .object(fields)
            }
            value = run!
        } else if components.starts(with: ["v1", "bindings"]) { value = .object(["id": .string(components.last!), "project_id": .string(project), "provider": .string("local_pty"), "repository_remote": .string("https://example.invalid/repo.git")]) }
        else { throw WorkbenchError.invalid("Unexpected fixture route \(method) \(path)") }
        let result = try reply(value, status: status)
        if method != "GET" { receipts[cacheKey] = result }
        if components.last == "commit", failCommitResponse { failCommitResponse = false; throw URLError(.networkConnectionLost) }
        if components.last == "assign", failAssignmentResponse { failAssignmentResponse = false; throw URLError(.networkConnectionLost) }
        return result
    }
}

private actor FixtureExecutionProvider: ExecutionProvider {
    var starts = 0
    func count() -> Int { starts }
    func start(_ execution: AuthorizedExecution) async throws -> ExecutionHandle { starts += 1; return ExecutionHandle(runID: execution.run.id, provider: "local_pty", terminalID: "local-fixture", pane: nil) }
    func attach(_ handle: ExecutionHandle) async throws -> TerminalSession { throw WorkbenchError.unavailable("Fixture has no terminal bytes") }
    func watch(_ handle: ExecutionHandle) async throws -> AsyncStream<ExecutionEvent> { AsyncStream { $0.finish() } }
    func adopt(_ execution: AuthorizedExecution, terminalID: String) async throws -> ExecutionHandle { ExecutionHandle(runID: execution.run.id, provider: "local_pty", terminalID: terminalID, pane: nil) }
    func close(_ handle: ExecutionHandle) async throws {}
}

@Suite final class WorkflowTests {
    private func directory() throws -> URL { let url = FileManager.default.temporaryDirectory.appendingPathComponent("fde-workflow-" + UUID().uuidString).resolvingSymlinksInPath(); try FileDurability.makePrivateDirectory(url); return url }
    private func components(_ server: WorkflowServer, at root: URL) async throws -> (DurableStore, BackendClient, UploadPipeline) {
        let credential = try await server.credential(), store = try DurableStore(url: root.appendingPathComponent("state.sqlite"))
        let client = try BackendClient(baseURL: URL(string: "http://127.0.0.1")!, allowLoopbackHTTP: true, transport: { try await server.transport($0) }, credential: { credential })
        let upload = UploadPipeline(client: client, store: store, accountID: credential.accountID, allowedObjectHosts: ["127.0.0.1"], allowLoopbackHTTP: true, objectTransport: { try await server.transport($0) })
        return (store, client, upload)
    }
    @Test func syncWorkflowPagesQueuesReconcilesLostCommitAndBlocksExpiredOrphans() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let materials = root.appendingPathComponent("materials"); try FileDurability.makePrivateDirectory(materials)
        try Data("local note".utf8).write(to: materials.appendingPathComponent("local.md"))
        let server = WorkflowServer(); let firstRemote = await server.seed(path: "one.md", text: "one"); await server.seed(path: "two.md", text: "two")
        let (store, client, upload) = try await components(server, at: root)
        let sync = SyncCoordinator(client: client, store: store, upload: upload)
        let project = server.project
        let pairing = try SyncPairing(accountID: client.accountID, deviceID: client.deviceID, projectID: project, directory: materials, managedDirectory: root.appendingPathComponent("managed"), mode: .bidirectional)
        try await sync.pair(pairing); try await sync.cycle(forceScan: true)
        #expect(try String(contentsOf: materials.appendingPathComponent("two.md"), encoding: .utf8) == "two")
        await server.setLostCommit()
        let worker = QueueProcessor(store: store, accountID: client.accountID, handlers: ["sync.upload": { try await sync.processUpload($0) }])
        await #expect(throws: (any Error).self) { try await worker.processNext() }
        // Another device advances the asset before the lost commit is reconciled.
        await server.seed(path: "local.md", text: "concurrent newer version")
        let retry = try #require(try store.lease(accountID: client.accountID, now: Date().addingTimeInterval(30)))
        try await sync.processUpload(retry.payload); try store.finish(id: retry.id, token: retry.leaseToken!)
        try await sync.cycle(forceScan: true)
        #expect(try store.pendingCount(accountID: client.accountID) == 0)
        #expect(await server.counters().0 == 1)
        #expect(await server.counters().1 == 4)
        #expect(try String(contentsOf: materials.appendingPathComponent("local.md"), encoding: .utf8) == "concurrent newer version")
        await server.erase(firstRemote); try await sync.cycle(forceScan: true)
        #expect(!FileManager.default.fileExists(atPath: materials.appendingPathComponent("one.md").path))
        let deletion = try #require(try await sync.status().first?.conflicts.first { $0.reason == "remote_deleted_original_preserved" })
        #expect(try String(contentsOf: deletion.preservedURL!, encoding: .utf8) == "one")
        await server.setExpired(true)
        await #expect(throws: (any Error).self) { try await sync.cycle(forceScan: true) }
        #expect(try await sync.status().first?.phase == "baseline_required")
        try Data("old unknown copy".utf8).write(to: materials.appendingPathComponent("orphan.md"))
        await server.setExpired(false); try await sync.cycle(forceScan: true)
        #expect(try await sync.status().first?.conflicts.contains { $0.path == "orphan.md" } == true)
        #expect(try store.pendingCount(accountID: client.accountID) == 0)
        await sync.stop()
    }
    @Test func recordingOutOfOrderSealAndConfirmedReplayReachCloudStop() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let server = WorkflowServer(); let (store, client, upload) = try await components(server, at: root)
        let journal = try RecordingJournal(store: store, directory: root.appendingPathComponent("recordings"))
        let manifest = try journal.prepare(ownerID: client.accountID, sources: [.microphone: "synthetic"])
        let first = try journal.begin(sessionID: manifest.id, trackID: manifest.tracks[0].id, at: 10, codec: "aac")
        let second = try journal.begin(sessionID: manifest.id, trackID: manifest.tracks[0].id, at: 20, codec: "aac")
        try Data("segment zero".utf8).write(to: first.localURL); try Data("segment one".utf8).write(to: second.localURL)
        try journal.seal(second, end: 30)
        let pipeline = RecordingUploadPipeline(client: client, journal: journal, upload: upload)
        await #expect(throws: (any Error).self) { try await pipeline.uploadSegment(sessionID: manifest.id, segmentID: second.id) }
        try journal.seal(first, end: 20)
        try await pipeline.uploadSegment(sessionID: manifest.id, segmentID: second.id)
        try await pipeline.uploadSegment(sessionID: manifest.id, segmentID: second.id) // queue finish was lost
        #expect(await server.counters().2 == [0, 1])
        #expect(await server.counters().0 == 2)
        try journal.setState(manifest.id, state: .stopped)
        try await pipeline.synchronizeMetadata(sessionID: manifest.id)
        try await pipeline.synchronizeMetadata(sessionID: manifest.id)
        #expect(await server.counters().3 == 1)
        #expect(try journal.manifest(manifest.id).segments.allSatisfy { $0.state == .cloudConfirmed })
    }
    @Test func captureProjectChoiceCopiesOwnershipAndResumesLostAssignmentWithoutDuplicateUpload() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let server = WorkflowServer(); let (store, client, _) = try await components(server, at: root)
        let originalStore = try DurableStore(url: root.appendingPathComponent("original.sqlite"))
        let original = try RecordingJournal(store: originalStore, directory: root.appendingPathComponent("original-recordings"))
        let owner = try RecordingJournal.localOwnerID(store: originalStore)
        let source = try original.prepare(ownerID: owner, sources: [.microphone: "synthetic"])
        let valid = try original.begin(sessionID: source.id, trackID: source.tracks[0].id, at: 10, codec: "aac")
        try Data("intact original bytes".utf8).write(to: valid.localURL); try original.seal(valid, end: 20)
        let corrupt = try original.begin(sessionID: source.id, trackID: source.tracks[0].id, at: 20, codec: "aac")
        try Data("known damaged interval".utf8).write(to: corrupt.localURL); try original.seal(corrupt, end: 30)
        try original.markCorrupt(corrupt, reason: "encoder_failure"); try original.setState(source.id, state: .stopped)
        let selected = root.appendingPathComponent("export-parent"); try FileDurability.makePrivateDirectory(selected)
        let copies = root.appendingPathComponent("account-copies"), project = Identifiers.uuid7()
        let helper = try CapturedMaterialSync(client: client, store: store, directory: copies, allowedObjectHosts: ["127.0.0.1"], allowLoopbackHTTP: true, objectTransport: { try await server.transport($0) })
        let unmappedAccountSource = Identifiers.uuid7()
        _ = try await helper.enqueue(sourceID: unmappedAccountSource, cloudSessionID: nil, exportedDirectory: nil,
                                     projectID: project, expectedRevision: 1, localOnly: false)
        #expect(try await helper.pendingExports().isEmpty)
        try await helper.synchronize()
        #expect(await server.captureAssignmentCounters().0 == 0)
        let reserved = try await helper.enqueue(sourceID: source.id, cloudSessionID: nil, exportedDirectory: nil, projectID: project, expectedRevision: 1)
        #expect(reserved.syncState == "pending" && reserved.revision == 2)
        #expect(try await helper.pendingExports() == [source.id])
        try await helper.synchronize() // No export, therefore no network creation.
        #expect(await server.captureAssignmentCounters().0 == 0)
        let exported = try original.exportCopy(sessionID: source.id, ownerID: owner, to: selected)
        _ = try await helper.provideExport(sourceID: source.id, exportedDirectory: exported.directory)
        await server.loseAssignmentResponse()
        await #expect(throws: (any Error).self) { try await helper.synchronize() }
        #expect(try await helper.assignment(sourceID: source.id)?.syncState == "pending")
        let copy = try #require(try store.all(RecordingManifest.self, namespace: "recordings").first)
        #expect(copy.id != source.id && copy.ownerID == client.accountID)
        #expect(copy.tracks[0].id != source.tracks[0].id && copy.segments[0].id != valid.id)
        #expect(copy.segments.count == 1 && copy.segments[0].state == .cloudConfirmed)
        #expect(copy.gaps.contains { $0.atNanoseconds == 20 && $0.endNanoseconds == 30 })
        let resumed = try CapturedMaterialSync(client: client, store: store, directory: copies, allowedObjectHosts: ["127.0.0.1"], allowLoopbackHTTP: true, objectTransport: { try await server.transport($0) })
        try await resumed.synchronize()
        let assignment = try #require(try await resumed.assignment(sourceID: source.id))
        #expect(assignment.syncState == "synced" && assignment.projectID == project && assignment.cloudInboxID != nil)
        let transferCounts = await server.counters(), assignmentCounts = await server.captureAssignmentCounters()
        #expect(transferCounts.0 == 1 && transferCounts.3 == 1)
        #expect(assignmentCounts.0 == 1 && assignmentCounts.1 >= 1)
        #expect(assignmentCounts.2 == 1 && assignmentCounts.3 == 1)
        #expect(try original.manifest(source.id).ownerID == owner)
        #expect(try original.manifest(source.id).segments[0].state == .sealed)
        #expect(try FileDurability.sha256(valid.localURL) == copy.segments[0].sha256)
        let otherCredential = try DeviceCredential(accountID: Identifiers.uuid7(), deviceID: Identifiers.uuid7(), token: "other-fixture", expiresAt: Date().addingTimeInterval(300))
        let otherClient = try BackendClient(baseURL: URL(string: "http://127.0.0.1")!, allowLoopbackHTTP: true, transport: { _ in throw WorkbenchError.invalid("Other account must not upload this queue") }, credential: { otherCredential })
        let other = try CapturedMaterialSync(client: otherClient, store: store, directory: copies, allowedObjectHosts: ["127.0.0.1"], allowLoopbackHTTP: true)
        #expect(try await other.assignment(sourceID: source.id) == nil)
        try await other.synchronize()
        let reenrolledCredential = try DeviceCredential(accountID: client.accountID, deviceID: Identifiers.uuid7(), token: "reenrolled-fixture", expiresAt: Date().addingTimeInterval(300))
        let reenrolledClient = try BackendClient(baseURL: URL(string: "http://127.0.0.1")!, allowLoopbackHTTP: true, transport: { _ in throw WorkbenchError.invalid("New device must not replay the previous device queue") }, credential: { reenrolledCredential })
        let reenrolled = try CapturedMaterialSync(client: reenrolledClient, store: store, directory: copies, allowedObjectHosts: ["127.0.0.1"], allowLoopbackHTTP: true)
        #expect(try await reenrolled.assignment(sourceID: source.id) == nil)
        #expect(try await reenrolled.pendingExports().isEmpty)
        try await reenrolled.synchronize()
        _ = try await resumed.enqueue(sourceID: source.id, cloudSessionID: nil, exportedDirectory: nil, projectID: nil, expectedRevision: 2)
        try await resumed.synchronize()
        #expect(try await resumed.assignment(sourceID: source.id)?.projectID == nil)
        #expect(await server.counters().0 == 1)
    }
    @Test func executionCoordinatorStartsOnceAndOnlyPostsMetadata() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let server = WorkflowServer(); let (store, client, _) = try await components(server, at: root)
        let (runID, _) = await server.makeRun(); let provider = FixtureExecutionProvider()
        let credential = try await server.credential()
        let account = AccountSession(credential: credential, store: store, load: { credential }, clear: {})
        let coordinator = try ExecutionCoordinator(client: client, store: store, providers: ["local_pty": provider], account: account)
        let validated = try await coordinator.resolve(ExecutionIntent.deepLink(URL(string: "fdewb://execution/\(runID)/start")!))
        let authorized = try ExecutionAuthorization.confirmFromNativeHost(validated)
        let handle = try await coordinator.start(authorized)
        #expect(try await coordinator.start(authorized) == handle)
        #expect(await provider.count() == 1)
        try await coordinator.record(runID: runID, event: ExecutionEvent(state: "working", terminalID: handle.terminalID, observedAt: Date(), needsConfirmation: true))
        let bodies = await server.observedBodies()
        #expect(bodies.count == 2)
        #expect(bodies.allSatisfy { Set($0.object!.keys).isSubset(of: ["state", "terminal_id", "workspace_changed"]) })
        await coordinator.deactivate()
    }
    @Test @MainActor func agentTickAndRevocationStopAccountWithoutCredentialWrites() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let server = WorkflowServer(); let credential = try await server.credential()
        let config = AgentConfiguration(backendURL: URL(string: "http://127.0.0.1")!, accountID: credential.accountID, deviceID: credential.deviceID, stateDirectory: root, credentialService: "test-only", agentBundleID: "invalid.fixture.agent", requireSignedIPC: false, allowLoopbackHTTP: true, developmentCredentialEnvironment: "FDE_TEST_TOKEN", developmentCredentialExpiresAt: credential.expiresAt, allowedObjectHosts: ["127.0.0.1"], pollSeconds: 5, pairings: [])
        let runtime = try AgentRuntime(configuration: config, credential: credential, loadCredential: { credential }, clearCredential: {}, transport: { try await server.transport($0) }, objectTransport: { try await server.transport($0) })
        let enrolledAccount = try #require(runtime.account)
        try await runtime.tick()
        #expect(try await runtime.status().accountActive)
        let id = try runtime.store.enqueue(accountID: credential.accountID, kind: "sync.upload", payload: Data(), key: Identifiers.uuid7(), replayPolicy: .idempotent)
        await server.revoke()
        await #expect(throws: (any Error).self) { try await runtime.tick() }
        #expect(try await !runtime.status().accountActive)
        #expect(try runtime.store.lease(accountID: credential.accountID) == nil)
        #expect(try runtime.store.item(id: id)?.state == .queued)
        #expect(runtime.account == nil)
        #expect(throws: (any Error).self) { try enrolledAccount.credential() }
        try await runtime.shutdown(forUpdate: true)
        #expect(try runtime.store.get(Date.self, namespace: "agent-checkpoints", key: "prepared-update") != nil)
    }
    @Test func migrationAndFileOperationRecoveryPreserveDurableState() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("state.sqlite"), account = Identifiers.uuid7()
        var store: DurableStore? = try DurableStore(url: database)
        let item = try store!.enqueue(accountID: account, kind: "fixture", payload: Data(), key: Identifiers.uuid7(), replayPolicy: .idempotent)
        store = nil
        func sql(_ statement: String) throws {
            var connection: OpaquePointer?
            guard sqlite3_open(database.path, &connection) == SQLITE_OK else { throw WorkbenchError.database("fixture open") }
            defer { sqlite3_close(connection) }
            guard sqlite3_exec(connection, statement, nil, nil, nil) == SQLITE_OK else { throw WorkbenchError.database("fixture setup") }
        }
        try sql("DROP TABLE account_control; PRAGMA user_version=1; UPDATE queue SET state='failed',attempts=12;")
        store = try DurableStore(url: database)
        #expect(try store!.item(id: item)?.state == .queued)
        try store!.suspendAccount(account, reason: "fixture")
        #expect(try store!.lease(accountID: account) == nil)
        store = nil; try sql("PRAGMA user_version=\(DurableStore.schemaVersion + 1);")
        #expect(throws: (any Error).self) { try DurableStore(url: database) }
        let local = root.appendingPathComponent("note.md"), incoming = root.appendingPathComponent("download")
        let preserved = root.appendingPathComponent("preserved"), operationID = Identifiers.uuid7()
        try Data("old".utf8).write(to: local); try Data("remote".utf8).write(to: incoming)
        let oldHash = try FileDurability.sha256(local), remoteHash = try FileDurability.sha256(incoming)
        let first = try ProtectedDownloads.install(incoming: incoming, destination: local, expectedSHA256: remoteHash, baselineSHA256: oldHash, preservedDirectory: preserved, preservationID: operationID)
        let replay = try ProtectedDownloads.install(incoming: incoming, destination: local, expectedSHA256: remoteHash, baselineSHA256: oldHash, preservedDirectory: preserved, preservationID: operationID)
        #expect(replay.preservedOriginal == first.preservedOriginal)
        #expect(try FileDurability.sha256(replay.preservedOriginal!) == oldHash)
        var baseline = SyncBaseline(cursor: "1", expiresAt: Date().addingTimeInterval(60), hashes: ["note.md": remoteHash])
        let deletionID = Identifiers.uuid7()
        let removed = try ProtectedDownloads.applyTombstone(destination: local, baselineSHA256: remoteHash, preservedDirectory: preserved, baseline: &baseline, path: "note.md", preservationID: deletionID)
        let removedReplay = try ProtectedDownloads.applyTombstone(destination: local, baselineSHA256: remoteHash, preservedDirectory: preserved, baseline: &baseline, path: "note.md", preservationID: deletionID)
        #expect(removed == removedReplay)
        #expect(try FileDurability.sha256(removedReplay!) == remoteHash)
    }
    @Test func swappedFileEditedBeforeCheckpointReopensWithThreeCopiesAndAdvancesCursor() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let materials = root.appendingPathComponent("materials"), managed = root.appendingPathComponent("managed")
        try FileDurability.makePrivateDirectory(materials)
        let server = WorkflowServer(); await server.seed(path: "note.md", text: "original local")
        let (store, client, upload) = try await components(server, at: root)
        let sync = SyncCoordinator(client: client, store: store, upload: upload)
        let pairing = try SyncPairing(accountID: client.accountID, deviceID: client.deviceID, projectID: server.project, directory: materials, managedDirectory: managed, mode: .bidirectional)
        try await sync.pair(pairing); try await sync.cycle(forceScan: true); await sync.stop()
        await server.seed(path: "note.md", text: "remote replacement")
        let remote = try #require(await server.currentAsset(path: "note.md"))
        let asset = SyncedAsset(id: remote.id, path: remote.path, versionID: remote.version, revision: Int(remote.revision), sha256: WorkflowServer.hash(remote.bytes))
        let incoming = managed.appendingPathComponent("download-before-crash")
        try remote.bytes.write(to: incoming)
        let local = materials.appendingPathComponent("note.md"), baseline = try FileDurability.sha256(local), operationID = Identifiers.uuid7()
        let namespace = "sync:\(client.accountID):\(client.deviceID)"
        let operationKey = pairing.id + ":" + remote.id + ":" + remote.version + ":note.md"
        let encodedAsset = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(asset))
        try store.put(JSONValue.object(["id": .string(operationID), "asset": encodedAsset, "baselineHash": .string(baseline), "incoming": .string(incoming.absoluteString)]), namespace: namespace + ":downloads", key: operationKey)
        let result = try ProtectedDownloads.install(incoming: incoming, destination: local, expectedSHA256: asset.sha256, baselineSHA256: baseline, preservedDirectory: managed.appendingPathComponent("preserved"), preservationID: operationID)
        // The process dies here: file swap durable, current.assets still on old version.
        try Data("edited after crash".utf8).write(to: local)
        let (reopenedStore, reopenedClient, reopenedUpload) = try await components(server, at: root)
        let reopened = SyncCoordinator(client: reopenedClient, store: reopenedStore, upload: reopenedUpload)
        try await reopened.restore(); try await reopened.cycle(forceScan: true)
        let status = try #require(try await reopened.status().first)
        #expect(status.cursor == 2)
        #expect(status.conflicts.contains { $0.reason == "ambiguous_swap_original_preserved" })
        let remoteCopy = try #require(status.conflicts.first { $0.reason == "ambiguous_swap_remote_preserved" }?.preservedURL)
        #expect(try String(contentsOf: local, encoding: .utf8) == "edited after crash")
        #expect(try String(contentsOf: result.preservedOriginal!, encoding: .utf8) == "original local")
        #expect(try String(contentsOf: remoteCopy, encoding: .utf8) == "remote replacement")
        #expect(try reopenedStore.pendingCount(accountID: client.accountID) == 0)
        await reopened.stop()
    }
    @Test func twelveObjectFailuresRemainRetryableAndReopenToOneCloudConfirmation() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let server = WorkflowServer(); let (store, client, upload) = try await components(server, at: root)
        let journal = try RecordingJournal(store: store, directory: root.appendingPathComponent("recordings"))
        let manifest = try journal.prepare(ownerID: client.accountID, sources: [.microphone: "synthetic"])
        let segment = try journal.begin(sessionID: manifest.id, trackID: manifest.tracks[0].id, at: 10, codec: "aac")
        try Data("durable sealed fixture".utf8).write(to: segment.localURL); try journal.seal(segment, end: 20)
        let pipeline = RecordingUploadPipeline(client: client, journal: journal, upload: upload)
        await server.failObjects(12)
        var queueID: String?, stableKey: String?
        for index in 0..<12 {
            let now = Date().addingTimeInterval(Double(index) * 4000)
            let item = try #require(try store.lease(accountID: client.accountID, now: now))
            queueID = item.id; stableKey = item.idempotencyKey
            await #expect(throws: (any Error).self) { try await pipeline.uploadSegment(sessionID: manifest.id, segmentID: segment.id) }
            try store.fail(id: item.id, token: item.leaseToken!, outcomeKnownNotApplied: false, now: now)
        }
        #expect(try store.item(id: queueID!)?.state == .queued)
        #expect(try store.item(id: queueID!)?.attempts == 12)
        let (reopenedStore, reopenedClient, reopenedUpload) = try await components(server, at: root)
        let recoveredJournal = try RecordingJournal(store: reopenedStore, directory: journal.directory)
        let recovered = RecordingUploadPipeline(client: reopenedClient, journal: recoveredJournal, upload: reopenedUpload)
        let lease = try #require(try reopenedStore.lease(accountID: client.accountID, now: Date().addingTimeInterval(60_000)))
        #expect(lease.idempotencyKey == stableKey)
        try await recovered.uploadSegment(sessionID: manifest.id, segmentID: segment.id)
        try reopenedStore.finish(id: lease.id, token: lease.leaseToken!)
        #expect(try recoveredJournal.manifest(manifest.id).segments[0].state == .cloudConfirmed)
        #expect(try reopenedStore.pendingCount(accountID: client.accountID) == 0)
        #expect(await server.counters().0 == 1)
        #expect(await server.counters().1 == 1)
        #expect(await server.counters().2 == [0])
    }
}
