import Foundation
import Testing
import WorkbenchAPI
@testable import WorkbenchCore

private actor TelemetryTransport {
    let deviceID: String
    var revision = 0
    var requests: [URLRequest] = []
    init(deviceID: String) { self.deviceID = deviceID }
    func transport(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        #expect(request.url?.path == "/v1/devices/\(deviceID)/telemetry")
        if request.httpMethod == "POST" {
            #expect(request.value(forHTTPHeaderField: "If-Match") == String(revision))
            try Identifiers.requireUUID7(try #require(request.value(forHTTPHeaderField: "Idempotency-Key")))
            revision += 1
            // Server applied the write; its reply never arrived. The next sample
            // must GET revision 1, not replay the unknown POST with revision 0.
            if revision == 1 { throw URLError(.timedOut) }
        }
        let body: JSONValue = .object(["id": .string(Identifiers.uuid7()), "device_id": .string(deviceID), "revision": .integer(Int64(revision)), "received_at": revision == 0 ? .null : .string("2026-11-29T12:00:00Z")])
        return (try JSONEncoder().encode(body), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite struct DeviceTelemetryTests {
    @Test func telemetryIsBoundedPrivateAndReconcilesLostAcknowledgement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fde-telemetry-" + Identifiers.uuid7())
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try DurableStore(url: root.appendingPathComponent("state.sqlite"))
        let account = Identifiers.uuid7(), device = Identifiers.uuid7(), now = Date()
        let credential = try DeviceCredential(accountID: account, deviceID: device, token: "synthetic-only", expiresAt: now.addingTimeInterval(3600))
        let transport = TelemetryTransport(deviceID: device)
        let client = try BackendClient(baseURL: URL(string: "http://127.0.0.1")!, allowLoopbackHTTP: true, transport: { try await transport.transport($0) }, credential: { credential })
        let queueID = try store.enqueue(accountID: account, kind: "fixture", payload: Data("private content".utf8), key: Identifiers.uuid7(), replayPolicy: .idempotent, now: now.addingTimeInterval(3600))
        let oldest = try #require(try store.oldestPendingAt(accountID: account))
        #expect(abs(oldest.timeIntervalSince(now)) < 2) // Not the future ready_at.
        let lease = try #require(try store.lease(accountID: account, now: now.addingTimeInterval(3601)))
        try store.fail(id: lease.id, token: lease.leaseToken!, outcomeKnownNotApplied: true, now: now.addingTimeInterval(7200))
        #expect(try store.oldestPendingAt(accountID: account) == oldest)

        func manifest(owner: String, intervals: [(Int64, Int64?, SegmentState)]) -> RecordingManifest {
            let id = Identifiers.uuid7(), track = Identifiers.uuid7()
            return RecordingManifest(schemaVersion: 1, id: id, ownerID: owner, utcAnchor: now, hostAnchorNanoseconds: 0, tracks: [RecordingTrack(id: track, kind: .screen, sourceID: "private-source")], state: .paused,
                segments: intervals.enumerated().map { index, range in RecordingSegment(id: Identifiers.uuid7(), sessionID: id, trackID: track, sequence: index, localURL: root.appendingPathComponent("private-\(index).mov"), startNanoseconds: range.0 * 1_000_000_000, endNanoseconds: range.1.map { $0 * 1_000_000_000 }, sha256: nil, size: nil, state: range.2, container: "mov", codec: "h264", cloudVersionID: nil, initializationDependencies: []) }, gaps: [])
        }
        for item in [manifest(owner: account, intervals: [(0, 10, .sealed), (0, 10, .sealed), (9, 15, .sealed), (15, 20, .cloudConfirmed), (20, nil, .writing), (20, 25, .corrupt)]), manifest(owner: account, intervals: [(0, 5, .sealed)]), manifest(owner: Identifiers.uuid7(), intervals: [(0, 50, .sealed)])] {
            try store.put(item, namespace: "recordings", key: item.id)
        }
        let directory = root.appendingPathComponent("documents"), managed = root.appendingPathComponent("recovery")
        try FileDurability.makePrivateDirectory(directory)
        let upload = UploadPipeline(client: client, store: store, accountID: account, allowedObjectHosts: ["127.0.0.1"], allowLoopbackHTTP: true)
        let sync = SyncCoordinator(client: client, store: store, upload: upload)
        let pairing = try SyncPairing(accountID: account, deviceID: device, projectID: Identifiers.uuid7(), directory: directory, managedDirectory: managed)
        try await sync.pair(pairing)
        let namespace = "sync:\(account):\(device)"
        var record = try #require(try store.get(JSONValue.self, namespace: namespace, key: pairing.id)?.object)
        let conflict = SyncConflict(id: Identifiers.uuid7(), path: "private-note.md", reason: "fixture", preservedURL: nil, createdAt: now)
        record["conflicts"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode([conflict]))
        try store.put(JSONValue.object(record), namespace: namespace, key: pairing.id)
        // Historical device namespaces for the same account still own records.
        let priorDevice = Identifiers.uuid7()
        var oldPairing = record["pairing"]!.object!; oldPairing["deviceID"] = .string(priorDevice)
        record["pairing"] = .object(oldPairing)
        try store.put(JSONValue.object(record), namespace: "sync:\(account):\(priorDevice)", key: pairing.id)
        try store.put(JSONValue.object(record), namespace: "sync:\(Identifiers.uuid7()):\(device)", key: pairing.id)
        try store.put("auxiliary download log", namespace: namespace + ":downloads", key: "fixture")
        let conflicts = try await sync.persistentConflictCount()
        #expect(conflicts == 2)
        await sync.stop()
        let health = CaptureHealthSnapshot(tracks: [.microphone: TrackHealth(lastMediaNanoseconds: 5, lastArrivalNanoseconds: 2_000_000_000, lastWriteNanoseconds: 1_000_000_000, rms: 0.25, idleScreen: false), .camera: TrackHealth(lastMediaNanoseconds: nil, lastArrivalNanoseconds: 3_000_000_000, lastWriteNanoseconds: nil, rms: nil, idleScreen: false)], stalledTracks: [.microphone], queuedUploads: 1, availableDiskBytes: nil)
        let unavailable = try DeviceTelemetryObservation.measure(store: store, accountID: account, agentRunning: true, recordingState: .recording, health: health)
        #expect(unavailable.body.object?["sync_conflict_count"] == .null)
        let observation = try DeviceTelemetryObservation.measure(store: store, accountID: account, agentRunning: true, recordingState: .recording, health: health, syncConflictCount: conflicts, hostNow: 4_000_000_000)
        #expect(observation.pendingRecordingDurationMilliseconds == 20_000)
        #expect(observation.pendingOperations == 1)
        #expect(observation.oldestPendingAt == oldest)
        let reporter = DeviceTelemetryReporter(client: client, store: store)
        #expect(await reporter.reportIfDue(observation, now: now) == .failed)
        #expect(try store.item(id: queueID)?.state == .queued)
        #expect(await reporter.reportIfDue(observation, now: now.addingTimeInterval(59)) == .skipped)
        // A new reporter/store instance cannot evade the durable rate limit.
        let reopened = try DurableStore(url: store.url)
        let next = DeviceTelemetryReporter(client: client, store: reopened)
        #expect(await next.reportIfDue(observation, now: now.addingTimeInterval(59)) == .skipped)
        #expect(await next.reportIfDue(observation, now: now.addingTimeInterval(60)) == .sent)
        let requests = await transport.requests
        #expect(requests.map(\.httpMethod) == ["GET", "POST", "GET", "POST"])
        #expect(requests[1].value(forHTTPHeaderField: "Idempotency-Key") != requests[3].value(forHTTPHeaderField: "Idempotency-Key"))
        let body = try #require(try JSONDecoder().decode(JSONValue.self, from: requests[3].httpBody!).object)
        #expect(Set(body.keys) == ["agent_running", "pending_operations", "oldest_pending_at", "disk_available_bytes", "recording_state", "recording_tracks", "pending_recording_duration_ms", "sync_conflict_count"])
        #expect(body["sync_conflict_count"] == .integer(2))
        #expect(body["disk_available_bytes"] == .null)
        let generatedDecoder = JSONDecoder()
        generatedDecoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let format = ISO8601DateFormatter(); format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return try #require(format.date(from: text))
        }
        let generated = try generatedDecoder.decode(Components.Schemas.DeviceTelemetryInput.self, from: requests[3].httpBody!)
        #expect(generated.pending_operations == 1)
        #expect(generated.disk_available_bytes == nil)
        #expect(generated.pending_recording_duration_ms == 20_000)
        #expect(generated.sync_conflict_count == 2)
        let tracks = try #require(body["recording_tracks"]?.array)
        #expect(tracks.allSatisfy { Set($0.object!.keys) == ["kind", "rms", "seconds_since_sample", "seconds_since_write", "stalled"] })
        #expect(tracks.first?.object?["seconds_since_sample"] == .null) // No camera sample yet.
        #expect(tracks.last?.object?["seconds_since_sample"] == .integer(2))
        #expect(!String(decoding: requests[3].httpBody!, as: UTF8.self).contains("private"))
        #expect(try store.pendingCount(accountID: account) == 1)
        try store.suspendAccount(account, reason: "fixture")
        #expect(await next.reportIfDue(observation, now: now.addingTimeInterval(120)) == .skipped)
        #expect(await transport.requests.count == 4)
    }
}
