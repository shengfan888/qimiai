import Foundation

/// A closed, metadata-only observation. Paths, source IDs, diagnostics, media and
/// terminal bytes have no field in this payload.
public struct DeviceTelemetryObservation: Sendable {
    public let agentRunning: Bool
    public let pendingOperations: Int
    public let oldestPendingAt: Date?
    public let diskAvailableBytes: Int64?
    public let syncConflictCount: Int64?
    public let recordingState: RecordingState
    public let recordingTracks: [JSONValue]
    public let pendingRecordingDurationMilliseconds: Int64?

    public static func measure(store: DurableStore, accountID: String, agentRunning: Bool,
                               recordingState: RecordingState, health: CaptureHealthSnapshot,
                               syncConflictCount: Int64? = nil,
                               hostNow: Int64 = CaptureTime.hostNow) throws -> Self {
        func elapsed(_ timestamp: Int64?) -> JSONValue {
            guard let timestamp else { return .null }
            return .number(max(0, (Double(hostNow) - Double(timestamp)) / 1_000_000_000))
        }
        let tracks: [JSONValue] = recordingState == .recording ? health.tracks.sorted { $0.key.rawValue < $1.key.rawValue }.map { kind, value in
            .object([
                "kind": .string(kind.rawValue),
                "rms": value.rms.flatMap { $0.isFinite && (0...1).contains($0) ? .number($0) : nil } ?? .null,
                "seconds_since_sample": value.lastMediaNanoseconds == nil ? .null : elapsed(value.lastArrivalNanoseconds),
                "seconds_since_write": elapsed(value.lastWriteNanoseconds),
                "stalled": .bool(health.stalledTracks.contains(kind))
            ])
        } : []
        return try store.transaction {
            Self(agentRunning: agentRunning, pendingOperations: try store.pendingCount(accountID: accountID),
                 oldestPendingAt: try store.oldestPendingAt(accountID: accountID),
                 diskAvailableBytes: health.availableDiskBytes.flatMap { $0 >= 0 ? $0 : nil },
                 syncConflictCount: syncConflictCount.flatMap { $0 >= 0 ? $0 : nil },
                 recordingState: recordingState, recordingTracks: tracks,
                 pendingRecordingDurationMilliseconds: pendingDuration(try store.all(RecordingManifest.self, namespace: "recordings").filter { $0.ownerID == accountID }))
        }
    }

    /// Union across tracks inside each session, then sum sessions. Only sealed,
    /// unconfirmed intervals have a known uploadable duration. A corrupt/writing
    /// tail is neither silently estimated nor counted as a completed segment.
    static func pendingDuration(_ manifests: [RecordingManifest]) -> Int64? {
        var nanoseconds: Int64 = 0
        func add(_ start: Int64, _ end: Int64) -> Bool {
            let duration = end.subtractingReportingOverflow(start)
            guard !duration.overflow else { return false }
            let sum = nanoseconds.addingReportingOverflow(duration.partialValue)
            guard !sum.overflow else { return false }
            nanoseconds = sum.partialValue; return true
        }
        for manifest in manifests {
            let intervals = manifest.segments.compactMap { segment -> (Int64, Int64)? in
                guard segment.state == .sealed, let end = segment.endNanoseconds, end >= segment.startNanoseconds else { return nil }
                return (segment.startNanoseconds, end)
            }.sorted { $0.0 < $1.0 }
            var combined: (Int64, Int64)?
            for interval in intervals {
                if let prior = combined {
                    if interval.0 <= prior.1 { combined = (prior.0, max(prior.1, interval.1)) }
                    else { guard add(prior.0, prior.1) else { return nil }; combined = interval }
                } else { combined = interval }
            }
            if let combined, !add(combined.0, combined.1) { return nil }
        }
        return nanoseconds / 1_000_000
    }

    var body: JSONValue {
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return .object([
            "agent_running": .bool(agentRunning), "pending_operations": .integer(Int64(pendingOperations)),
            "oldest_pending_at": oldestPendingAt.map { .string(formatter.string(from: $0)) } ?? .null,
            "disk_available_bytes": diskAvailableBytes.map(JSONValue.integer) ?? .null,
            "sync_conflict_count": syncConflictCount.map(JSONValue.integer) ?? .null,
            "recording_state": .string(recordingState.rawValue), "recording_tracks": .array(recordingTracks),
            "pending_recording_duration_ms": pendingRecordingDurationMilliseconds.map(JSONValue.integer) ?? .null
        ])
    }
}

public actor DeviceTelemetryReporter {
    public enum Outcome: Sendable, Equatable { case skipped, sent, failed }
    private struct Revision: Decodable, Sendable { let device_id: String; let revision: Int; let received_at: Date? }
    private let client: BackendClient
    private let store: DurableStore
    private var inFlight = false
    public init(client: BackendClient, store: DurableStore) { self.client = client; self.store = store }

    /// Never enters the work queue or throws into sync/capture. Persist the attempt
    /// before I/O so restarting does not evade the one-minute limit. Every later
    /// observation reads the server's revision, including after a lost POST reply.
    @discardableResult public func reportIfDue(_ observation: DeviceTelemetryObservation, now: Date = Date()) async -> Outcome {
        guard !inFlight, !Task.isCancelled else { return .skipped }
        do {
            guard try store.accountIsActive(client.accountID) else { return .skipped }
            let key = client.accountID + "/" + client.deviceID
            if let last = try store.get(Date.self, namespace: "telemetry-attempt", key: key), now.timeIntervalSince(last) < 60 { return .skipped }
            try store.put(now, namespace: "telemetry-attempt", key: key)
            inFlight = true; defer { inFlight = false }
            let path = ["devices", client.deviceID, "telemetry"]
            let current = try await client.request(Revision.self, path: path).value
            guard current.device_id == client.deviceID, current.revision >= 0 else { return .failed }
            try Task.checkCancellation()
            let receipt = try await client.request(Revision.self, method: "POST", path: path, body: observation.body,
                                                   idempotencyKey: Identifiers.uuid7(), ifMatch: String(current.revision)).value
            guard receipt.device_id == client.deviceID, receipt.revision > current.revision, receipt.received_at != nil else { return .failed }
            return .sent
        } catch { return .failed }
    }
}
