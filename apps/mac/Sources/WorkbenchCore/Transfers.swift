import Foundation

public struct UploadDestination: Codable, Sendable, Equatable {
    public let projectID: String?
    public let assetID: String?
    public let baseVersionID: String?
    public let assetRevision: Int?
    public let audience: String
    public let mediaType: String
    public let syncRootID: String?
    public let baselineToken: String?
    public let syncCursor: Int64?
    public init(projectID: String? = nil, assetID: String? = nil, baseVersionID: String? = nil, assetRevision: Int? = nil, audience: String = "private", mediaType: String = "application/octet-stream", syncRootID: String? = nil, baselineToken: String? = nil, syncCursor: Int64? = nil) throws {
        guard ["private", "internal"].contains(audience), assetID == nil || (assetRevision != nil && baseVersionID != nil), syncRootID == nil || (baselineToken != nil && syncCursor != nil) else { throw WorkbenchError.invalid("Upload destination/version/baseline") }
        self.projectID = projectID; self.assetID = assetID; self.baseVersionID = baseVersionID; self.assetRevision = assetRevision; self.audience = audience; self.mediaType = mediaType; self.syncRootID = syncRootID; self.baselineToken = baselineToken; self.syncCursor = syncCursor
    }
}

private struct UploadCheckpoint: Codable {
    let file: StagedFile
    let destination: UploadDestination
    let createKey: String
    let completeKey: String
    let commitKey: String
    let manifest: JSONValue
    var uploadID: String?
    var uploadRevision: Int64?
    var partBytes: Int
    var etags: [Int: String]
    var completionRequested: Bool
    var version: JSONValue?
}

/// Resumable multipart transport. Every server write has a persistent key. A
/// presigned object PUT receives no Workbench bearer and follows no redirects.
public actor UploadPipeline {
    private let client: BackendClient
    private let store: DurableStore
    public nonisolated let accountID: String
    private let objectSession: URLSession
    private let allowedObjectHosts: Set<String>
    private let allowLoopbackHTTP: Bool
    private let objectTransport: BackendClient.Transport?
    public init(client: BackendClient, store: DurableStore, accountID: String, allowedObjectHosts: Set<String>, allowLoopbackHTTP: Bool = false, objectTransport: BackendClient.Transport? = nil) {
        self.client = client; self.store = store; self.accountID = accountID; self.allowedObjectHosts = allowedObjectHosts; self.allowLoopbackHTTP = allowLoopbackHTTP
        self.objectTransport = objectTransport
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCache = nil
        config.timeoutIntervalForRequest = 120; config.timeoutIntervalForResource = 600
        objectSession = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }
    deinit { objectSession.invalidateAndCancel() }
    public func upload(_ file: StagedFile, to destination: UploadDestination, manifest: JSONValue = .object([:])) async throws -> JSONValue {
        guard client.accountID == accountID else { throw WorkbenchError.permission("Upload account mismatch") }
        guard file.size > 0, try FileDurability.sha256(file.url) == file.sha256 else { throw WorkbenchError.conflict("Staged bytes absent or changed") }
        let namespace = "uploads:\(accountID)"
        var checkpoint = try store.get(UploadCheckpoint.self, namespace: namespace, key: file.id) ?? UploadCheckpoint(file: file, destination: destination, createKey: Identifiers.uuid7(), completeKey: Identifiers.uuid7(), commitKey: Identifiers.uuid7(), manifest: manifest, uploadID: nil, uploadRevision: nil, partBytes: 0, etags: [:], completionRequested: false, version: nil)
        guard checkpoint.file == file, checkpoint.destination == destination, checkpoint.manifest == manifest else { throw WorkbenchError.conflict("Staged upload contract changed") }
        if let version = checkpoint.version { return version }
        try store.put(checkpoint, namespace: namespace, key: file.id)
        if checkpoint.uploadID == nil {
            var body: [String: JSONValue] = ["filename": .string((file.relativePath as NSString).lastPathComponent), "size": .integer(file.size), "media_type": .string(destination.mediaType), "audience": .string(destination.audience)]
            if let value = destination.projectID { body["project_id"] = .string(value) }
            if let value = destination.assetID { body["asset_id"] = .string(value) }
            if let value = destination.baseVersionID { body["base_version_id"] = .string(value) }
            if destination.syncRootID != nil { body["path"] = .string(file.relativePath); body["filename"] = .string((file.relativePath as NSString).lastPathComponent) }
            let created = try await client.request(JSONValue.self, method: "POST", path: ["uploads"], body: .object(body), idempotencyKey: checkpoint.createKey).value.object
            guard let id = created?["id"]?.string, let revision = created?["revision"]?.integer, let partBytes = created?["part_size"]?.integer,
                  (1...67_108_864).contains(partBytes) else { throw WorkbenchError.invalid("Upload response schema/part size") }
            checkpoint.uploadID = id; checkpoint.uploadRevision = revision; checkpoint.partBytes = Int(partBytes)
            try store.put(checkpoint, namespace: namespace, key: file.id)
        }
        let uploadID = checkpoint.uploadID!
        let partBytes = checkpoint.partBytes
        if !checkpoint.completionRequested {
            let remote = try await client.request(JSONValue.self, path: ["uploads", uploadID]).value.object
            if ["verifying", "verified", "committed"].contains(remote?["status"]?.string ?? "") {
                checkpoint.completionRequested = true; try store.put(checkpoint, namespace: namespace, key: file.id)
            }
        }
        if !checkpoint.completionRequested {
            let fileHandle = try FileHandle(forReadingFrom: file.url); defer { try? fileHandle.close() }
            let count = Int((file.size + Int64(partBytes) - 1) / Int64(partBytes))
            for number in 1...count where checkpoint.etags[number] == nil {
                try Task.checkCancellation()
                // Signing has no content side effect. Fresh keys refresh expired
                // URLs instead of replaying a cached 300-second credential.
                let signed = try await client.request(JSONValue.self, method: "POST", path: ["uploads", uploadID, "parts", String(number)], idempotencyKey: Identifiers.uuid7()).value.object
                guard signed?["method"]?.string == "PUT", let value = signed?["url"]?.string, let url = URL(string: value), let host = url.host,
                      allowedObjectHosts.contains(host), url.user == nil, url.password == nil,
                      url.scheme == "https" || (allowLoopbackHTTP && ["localhost", "127.0.0.1", "::1"].contains(host) && url.scheme == "http") else { throw WorkbenchError.permission("Object upload destination rejected") }
                try fileHandle.seek(toOffset: UInt64(number - 1) * UInt64(partBytes))
                let expected = min(partBytes, Int(file.size - Int64(number - 1) * Int64(partBytes)))
                guard signed?["size"]?.integer == Int64(expected) else { throw WorkbenchError.conflict("Server part length does not match staging") }
                guard let bytes = try fileHandle.read(upToCount: expected), bytes.count == expected else { throw WorkbenchError.conflict("Staged file truncated") }
                var request = URLRequest(url: url); request.httpMethod = "PUT"
                request.setValue(String(bytes.count), forHTTPHeaderField: "Content-Length")
                let response: URLResponse
                if let objectTransport { request.httpBody = bytes; (_, response) = try await objectTransport(request) }
                else { (_, response) = try await objectSession.upload(for: request, from: bytes) }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), let etag = http.value(forHTTPHeaderField: "ETag"), !etag.isEmpty else { throw WorkbenchError.unavailable("Multipart PUT unconfirmed; same part may be replayed") }
                checkpoint.etags[number] = etag; try store.put(checkpoint, namespace: namespace, key: file.id)
            }
            guard try FileDurability.sha256(file.url) == file.sha256 else { throw WorkbenchError.conflict("Staged content changed during upload") }
            let parts = checkpoint.etags.keys.sorted().map { JSONValue.object(["number": .integer(Int64($0)), "etag": .string(checkpoint.etags[$0]!)]) }
            _ = try await client.request(JSONValue.self, method: "POST", path: ["uploads", uploadID, "complete"], body: .object(["sha256": .string(file.sha256), "parts": .array(parts)]), idempotencyKey: checkpoint.completeKey, ifMatch: String(checkpoint.uploadRevision!))
            checkpoint.completionRequested = true; try store.put(checkpoint, namespace: namespace, key: file.id)
        }
        let status = try await client.request(JSONValue.self, path: ["uploads", uploadID]).value.object?["status"]?.string
        guard status == "verified" || status == "committed" else { throw WorkbenchError.unavailable("Upload status \(status ?? "unknown"); verification must complete before commit") }
        var commit: [String: JSONValue] = ["manifest": manifest]
        if let value = destination.baseVersionID { commit["base_version_id"] = .string(value) }
        if let value = destination.syncRootID { commit["sync_root_id"] = .string(value) }
        if let value = destination.baselineToken { commit["baseline_token"] = .string(value) }
        if let value = destination.syncCursor { commit["sync_cursor"] = .integer(value) }
        let version = try await client.request(JSONValue.self, method: "POST", path: ["uploads", uploadID, "commit"], body: .object(commit), idempotencyKey: checkpoint.commitKey, ifMatch: destination.assetRevision.map(String.init)).value
        guard version.object?["sha256"]?.string == file.sha256, version.object?["size"]?.integer == file.size else { throw WorkbenchError.conflict("Committed version receipt mismatch") }
        checkpoint.version = version; try store.put(checkpoint, namespace: namespace, key: file.id)
        return version
    }
}

public extension BackendClient {
    func downloadVersion(id: String, expectedSHA256: String, into temporaryDirectory: URL) async throws -> URL {
        try Identifiers.requireUUID7(id)
        let request = try makeRequest(method: "GET", path: ["assets", "versions", id, "download"])
        // Reuse the authenticated session with the same redirect policy. No URL
        // from web content can become an authenticated download endpoint.
        return try await download(request: request, expectedSHA256: expectedSHA256, into: temporaryDirectory)
    }
    func registerSyncRoot(projectID: String, fingerprint: String, writerID: String, exclusions: [String], key: String) async throws -> JSONValue {
        try Identifiers.requireUUID7(projectID)
        return try await request(JSONValue.self, method: "POST", path: ["sync", "roots"], body: .object(["project_id": .string(projectID), "root_fingerprint": .string(fingerprint), "writer_id": .string(writerID), "exclusions": .array(exclusions.map(JSONValue.string))]), idempotencyKey: key).value
    }
    func requestBaseline(rootID: String, revision: Int, key: String) async throws -> JSONValue {
        try Identifiers.requireUUID7(rootID)
        return try await request(JSONValue.self, method: "POST", path: ["sync", "roots", rootID, "baseline"], idempotencyKey: key, ifMatch: String(revision)).value
    }
    func syncChanges(projectID: String, cursor: Int64) async throws -> JSONValue {
        try Identifiers.requireUUID7(projectID)
        return try await request(JSONValue.self, path: ["projects", projectID, "sync", "changes"], query: [URLQueryItem(name: "cursor", value: String(cursor))]).value
    }
    func acknowledgeSyncCursor(rootID: String, baselineToken: String, cursor: Int64, revision: Int, key: String) async throws -> JSONValue {
        try Identifiers.requireUUID7(rootID)
        return try await request(JSONValue.self, method: "POST", path: ["sync", "roots", rootID, "cursor"], body: .object(["baseline_token": .string(baselineToken), "cursor": .integer(cursor)]), idempotencyKey: key, ifMatch: String(revision)).value
    }
}

private struct CaptureMapping: Codable {
    var serverSessionID: String
    var trackIDs: [String: String]
    var segmentIDs: [String: String]
    var segmentRevisions: [String: Int64]
    var confirmationKeys: [String: String]
}
private struct CaptureLifecycleCheckpoint: Codable {
    var gapKeys: [String: String] = [:]
    var sentGaps: Set<String> = []
    var stopKey = Identifiers.uuid7()
    var stopRevision: Int64?
    var stopped = false
}

public actor RecordingUploadPipeline {
    private let client: BackendClient
    private let journal: RecordingJournal
    private let upload: UploadPipeline
    private var processing = false
    public init(client: BackendClient, journal: RecordingJournal, upload: UploadPipeline) { self.client = client; self.journal = journal; self.upload = upload }
    public static func serverSessionID(store: DurableStore, ownerID: String, sessionID: String) throws -> String? {
        try store.get(CaptureMapping.self, namespace: "capture-mapping:\(ownerID)", key: sessionID)?.serverSessionID
    }
    public func uploadSegment(sessionID: String, segmentID: String) async throws {
        guard !processing else { throw WorkbenchError.unavailable("Recording upload already in progress") }
        processing = true; defer { processing = false }
        let manifest = try journal.manifest(sessionID)
        guard manifest.ownerID == client.accountID else { throw WorkbenchError.permission("Recording owner mismatch") }
        guard let requested = manifest.segments.first(where: { $0.id == segmentID }) else { throw WorkbenchError.invalid("Recording segment") }
        // A crash after durable confirmation but before queue finish is a completed replay.
        if requested.state == .cloudConfirmed || requested.state == .localRemoved { return }
        let predecessors = manifest.segments.filter { $0.trackID == requested.trackID && $0.sequence <= requested.sequence }.sorted { $0.sequence < $1.sequence }
        guard !predecessors.contains(where: { $0.state == .writing }) else { throw WorkbenchError.unavailable("Earlier segment is still finalizing") }
        for segment in predecessors where segment.state == .sealed {
            try await uploadOne(sessionID: sessionID, segmentID: segment.id)
        }
        guard requested.state != .corrupt else { throw WorkbenchError.conflict("Corrupt tail requires gap reporting, not upload") }
    }
    private func uploadOne(sessionID: String, segmentID: String) async throws {
        let manifest = try journal.manifest(sessionID)
        guard manifest.ownerID == upload.accountID, manifest.ownerID == client.accountID else { throw WorkbenchError.permission("Recording belongs to another account") }
        guard let segment = manifest.segments.first(where: { $0.id == segmentID }), segment.state == .sealed,
              let hash = segment.sha256, let size = segment.size, let end = segment.endNanoseconds else { throw WorkbenchError.conflict("Only sealed durable segments may upload") }
        let namespace = "capture-mapping:\(manifest.ownerID)"
        var mapping: CaptureMapping
        if let saved = try journal.store.get(CaptureMapping.self, namespace: namespace, key: sessionID) { mapping = saved }
        else {
            let created = try await client.request(JSONValue.self, method: "POST", path: ["capture", "sessions"], body: .object(["label": .string("Recording \(sessionID)"), "utc_origin": .string(ISO8601DateFormatter().string(from: manifest.utcAnchor)), "monotonic_origin_ns": .integer(manifest.hostAnchorNanoseconds)]), idempotencyKey: sessionID).value.object
            guard let id = created?["id"]?.string else { throw WorkbenchError.invalid("Capture session response") }
            mapping = CaptureMapping(serverSessionID: id, trackIDs: [:], segmentIDs: [:], segmentRevisions: [:], confirmationKeys: [:])
            try journal.store.put(mapping, namespace: namespace, key: sessionID)
        }
        guard let track = manifest.tracks.first(where: { $0.id == segment.trackID }) else { throw WorkbenchError.invalid("Recording track") }
        if mapping.trackIDs[track.id] == nil {
            let created = try await client.request(JSONValue.self, method: "POST", path: ["capture", "sessions", mapping.serverSessionID, "tracks"], body: .object(["source_kind": .string(track.kind.rawValue), "source_reference": .string(track.sourceID), "encoding": .object(["container": .string("mov"), "codec": .string(segment.codec)]), "timescale": .integer(1_000_000_000)]), idempotencyKey: track.id).value.object
            guard let id = created?["id"]?.string else { throw WorkbenchError.invalid("Capture track response") }
            mapping.trackIDs[track.id] = id; try journal.store.put(mapping, namespace: namespace, key: sessionID)
        }
        if mapping.segmentIDs[segment.id] == nil {
            let sealed = try await client.request(JSONValue.self, method: "POST", path: ["capture", "sessions", mapping.serverSessionID, "tracks", mapping.trackIDs[track.id]!, "segments"], body: .object([
                "sequence": .integer(Int64(segment.sequence)), "start_ns": .integer(segment.startNanoseconds), "end_ns": .integer(end), "sha256": .string(hash), "size": .integer(size), "encoding": .object(["container": .string("mov"), "codec": .string(segment.codec)]), "local_durable": .bool(true), "corrupt": .bool(false)
            ]), idempotencyKey: segment.id).value.object
            guard let id = sealed?["id"]?.string, let revision = sealed?["revision"]?.integer else { throw WorkbenchError.invalid("Capture segment response") }
            mapping.segmentIDs[segment.id] = id; mapping.segmentRevisions[segment.id] = revision; mapping.confirmationKeys[segment.id] = Identifiers.uuid7()
            try journal.store.put(mapping, namespace: namespace, key: sessionID)
        }
        let staged = StagedFile(id: segment.id, relativePath: segment.localURL.lastPathComponent, url: segment.localURL, sha256: hash, size: size)
        let version = try await upload.upload(staged, to: UploadDestination(mediaType: "video/quicktime"))
        guard let versionID = version.object?["id"]?.string else { throw WorkbenchError.invalid("Committed recording version") }
        let receipt = try await client.request(JSONValue.self, method: "POST", path: ["capture", "segments", mapping.segmentIDs[segment.id]!, "cloud-confirm"], body: .object(["version_id": .string(versionID)]), idempotencyKey: mapping.confirmationKeys[segment.id]!, ifMatch: String(mapping.segmentRevisions[segment.id]!)).value.object
        guard receipt?["local_cleanup_allowed"] == .bool(true), receipt?["sha256"]?.string == hash, receipt?["size"]?.integer == size, receipt?["asset_version_id"]?.string == versionID else { throw WorkbenchError.conflict("Recording cloud confirmation receipt mismatch") }
        try journal.confirmCloud(sessionID: sessionID, segmentID: segmentID, versionID: versionID, sha256: hash, size: size)
    }
    /// Periodic durable projection of local metadata; segment bytes remain on their
    /// independent queue. Point-only legacy/crash gaps are not invented durations.
    public func synchronizeMetadata(sessionID: String) async throws {
        guard !processing else { throw WorkbenchError.unavailable("Recording worker busy") }
        processing = true; defer { processing = false }
        let manifest = try journal.manifest(sessionID)
        guard manifest.ownerID == client.accountID else { throw WorkbenchError.permission("Recording owner mismatch") }
        let namespace = "capture-mapping:\(manifest.ownerID)"
        var mapping: CaptureMapping
        if let saved = try journal.store.get(CaptureMapping.self, namespace: namespace, key: sessionID) { mapping = saved }
        else {
            let response = try await client.request(JSONValue.self, method: "POST", path: ["capture", "sessions"], body: .object(["label": .string("Recording \(sessionID)"), "utc_origin": .string(ISO8601DateFormatter().string(from: manifest.utcAnchor)), "monotonic_origin_ns": .integer(manifest.hostAnchorNanoseconds)]), idempotencyKey: sessionID).value
            mapping = CaptureMapping(serverSessionID: try response.requiredString("id"), trackIDs: [:], segmentIDs: [:], segmentRevisions: [:], confirmationKeys: [:]); try journal.store.put(mapping, namespace: namespace, key: sessionID)
        }
        var checkpoint = try journal.store.get(CaptureLifecycleCheckpoint.self, namespace: namespace + ":lifecycle", key: sessionID) ?? CaptureLifecycleCheckpoint()
        if checkpoint.stopped { return }
        for track in manifest.tracks where mapping.trackIDs[track.id] == nil {
            let codec = manifest.segments.first(where: { $0.trackID == track.id })?.codec ?? ([RecordingTrackKind.screen, .camera].contains(track.kind) ? "h264" : "aac")
            let response = try await client.request(JSONValue.self, method: "POST", path: ["capture", "sessions", mapping.serverSessionID, "tracks"], body: .object(["source_kind": .string(track.kind.rawValue), "source_reference": .string(track.sourceID), "encoding": .object(["container": .string("mov"), "codec": .string(codec)]), "timescale": .integer(1_000_000_000)]), idempotencyKey: track.id).value
            mapping.trackIDs[track.id] = try response.requiredString("id"); try journal.store.put(mapping, namespace: namespace, key: sessionID)
        }
        for (index, gap) in manifest.gaps.enumerated() {
            let identifier = String(index)
            guard !checkpoint.sentGaps.contains(identifier), let end = gap.endNanoseconds, end > gap.atNanoseconds else { continue }
            if checkpoint.gapKeys[identifier] == nil { checkpoint.gapKeys[identifier] = Identifiers.uuid7(); try journal.store.put(checkpoint, namespace: namespace + ":lifecycle", key: sessionID) }
            let reason: String
            if gap.reason.contains("sleep") { reason = "sleep" }
            else if gap.reason.contains("permission") { reason = "permission_revoked" }
            else if gap.reason.contains("disk") { reason = "disk_full" }
            else if gap.reason.contains("encoder") { reason = "encoder_failure" }
            else if gap.reason.contains("process_interrupted") { reason = "crash" }
            else { reason = "unknown" }
            var body: [String: JSONValue] = ["start_ns": .integer(gap.atNanoseconds), "end_ns": .integer(end), "reason": .string(reason), "detail": .string(gap.reason)]
            if let track = gap.trackID, let remote = mapping.trackIDs[track] { body["track_id"] = .string(remote) }
            _ = try await client.request(JSONValue.self, method: "POST", path: ["capture", "sessions", mapping.serverSessionID, "gaps"], body: .object(body), idempotencyKey: checkpoint.gapKeys[identifier]!)
            checkpoint.sentGaps.insert(identifier); try journal.store.put(checkpoint, namespace: namespace + ":lifecycle", key: sessionID)
        }
        if [.stopped, .interrupted].contains(manifest.state), !manifest.segments.contains(where: { $0.state == .writing || $0.state == .sealed }) {
            if checkpoint.stopRevision == nil {
                let remote = try await client.request(JSONValue.self, path: ["capture", "sessions", mapping.serverSessionID]).value
                checkpoint.stopRevision = try remote.requiredInteger("revision"); try journal.store.put(checkpoint, namespace: namespace + ":lifecycle", key: sessionID)
            }
            _ = try await client.request(JSONValue.self, method: "POST", path: ["capture", "sessions", mapping.serverSessionID, "stop"], body: .object(["reason": .string(manifest.state.rawValue)]), idempotencyKey: checkpoint.stopKey, ifMatch: String(checkpoint.stopRevision!))
            checkpoint.stopped = true; try journal.store.put(checkpoint, namespace: namespace + ":lifecycle", key: sessionID)
        }
    }
}
