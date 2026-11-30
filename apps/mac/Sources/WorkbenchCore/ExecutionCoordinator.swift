import Foundation
import CryptoKit

private struct ExecutionCheckpoint: Codable {
    let runID: String
    let binding: ExecutionBinding
    var handle: ExecutionHandle?
    var launchAttempted = false
    var closed = false
    var lastObservedAt: Date?
    var lastRevision: Int?
}
private struct PendingObservation: Codable {
    var id: String
    let runID: String
    let state: String
    let terminalID: String?
    let workspaceChanged: Bool
    let observedAt: Date?
    var revision: Int
    var attempted: Bool?
}
public struct ReviewedExecutionBrief: Sendable {
    public let runID: String
    public let text: String
    public let sha256: String
    fileprivate let expiresAt: Date
    fileprivate let requestBody: JSONValue
}

/// Owned by the native execution host, never the background capture Agent or web
/// content. Provider bytes are returned directly to that host and never enter HTTP.
public actor ExecutionCoordinator {
    private let client: BackendClient
    private let store: DurableStore
    private let providers: [String: any ExecutionProvider]
    private let account: AccountSession
    private var watching: [String: Task<Void, Never>] = [:]
    private var starting: Set<String> = []
    private var observer: (@Sendable (String, ExecutionEvent) -> Void)?
    public func setObserver(_ observer: @escaping @Sendable (String, ExecutionEvent) -> Void) { self.observer = observer }
    private var namespace: String { "execution:\(client.accountID):\(client.deviceID)" }
    public init(client: BackendClient, store: DurableStore, providers: [String: any ExecutionProvider], account: AccountSession) throws {
        guard client.accountID == account.accountID, client.deviceID == account.deviceID else { throw WorkbenchError.permission("Execution account/device mismatch") }
        self.client = client; self.store = store; self.providers = providers; self.account = account
        account.onDeactivate { [weak self] in await self?.deactivate() }
        client.onCredentialInvalid { reason in try? await account.deactivate(reason: reason) }
    }
    public func resolve(_ intent: ExecutionIntent) async throws -> ValidatedExecution {
        _ = try account.credential()
        guard try store.accountIsActive(client.accountID) else { throw WorkbenchError.permission("Account suspended") }
        return try await ExecutionAuthorization.resolve(intent, client: client, accountID: client.accountID, deviceID: client.deviceID)
    }
    private func refreshed(_ execution: AuthorizedExecution) async throws -> AuthorizedExecution {
        guard Date().timeIntervalSince(execution.confirmedAt) >= 0, Date().timeIntervalSince(execution.confirmedAt) < 30 else { throw WorkbenchError.permission("Fresh native consent required") }
        let validated = try await resolve(ExecutionIntent(runID: execution.run.id, action: execution.action))
        guard validated.binding == execution.binding else { throw WorkbenchError.conflict("Execution target changed; confirm again") }
        return try ExecutionAuthorization.confirmFromNativeHost(validated)
    }
    public func start(_ execution: AuthorizedExecution) async throws -> ExecutionHandle {
        _ = try account.credential()
        let id = execution.run.id
        guard !starting.contains(id) else { throw WorkbenchError.unavailable("Execution start already in progress") }
        starting.insert(id); defer { starting.remove(id) }
        if let existing = try store.get(ExecutionCheckpoint.self, namespace: namespace, key: id), existing.launchAttempted {
            _ = try await client.execution(runID: id) // Rechecks device, policy and deployment generation.
            guard !existing.closed, let handle = existing.handle else { throw WorkbenchError.unknownOutcome("Prior launch needs explicit reconciliation/adoption") }
            try await flushObservations(runID: id); try await watch(handle); return handle
        }
        let execution = try await refreshed(execution)
        guard execution.action == .start, let provider = providers[execution.run.provider] else { throw WorkbenchError.unavailable("Execution provider disabled") }
        var checkpoint = ExecutionCheckpoint(runID: id, binding: execution.binding, launchAttempted: true)
        try store.put(checkpoint, namespace: namespace, key: id)
        // Never repeat this call after an uncertain outcome. Provider and coordinator
        // each keep a durable marker before spawning a command.
        let handle = try await provider.start(execution)
        checkpoint.handle = handle; try store.put(checkpoint, namespace: namespace, key: id)
        try enqueueObservation(runID: id, revision: execution.run.revision, event: ExecutionEvent(state: "ready", terminalID: handle.terminalID, observedAt: Date(), needsConfirmation: false))
        try await flushObservations(runID: id); try await watch(handle); return handle
    }
    public func adopt(_ execution: AuthorizedExecution, terminalID: String) async throws -> ExecutionHandle {
        let execution = try await refreshed(execution)
        guard let provider = providers[execution.run.provider] else { throw WorkbenchError.unavailable("Execution provider disabled") }
        let handle = try await provider.adopt(execution, terminalID: terminalID)
        try store.put(ExecutionCheckpoint(runID: execution.run.id, binding: execution.binding, handle: handle, launchAttempted: true), namespace: namespace, key: execution.run.id)
        try enqueueObservation(runID: handle.runID, revision: execution.run.revision, event: ExecutionEvent(state: "ready", terminalID: terminalID, observedAt: Date(), needsConfirmation: false))
        try await flushObservations(runID: handle.runID); try await watch(handle); return handle
    }
    public func open(_ execution: AuthorizedExecution) async throws -> TerminalSession {
        let execution = try await refreshed(execution)
        guard let provider = providers[execution.run.provider], let checkpoint = try store.get(ExecutionCheckpoint.self, namespace: namespace, key: execution.run.id), !checkpoint.closed, let handle = checkpoint.handle, execution.run.terminalID == handle.terminalID else { throw WorkbenchError.conflict("Explicit adoption required for unknown terminal") }
        // Restoring the provider's binding uses its read-only adoption checks.
        _ = try await provider.adopt(execution, terminalID: handle.terminalID)
        try await watch(handle); return try await provider.attach(handle)
    }
    /// Attach only a handle this native coordinator already launched and persisted.
    /// Fetching the run again rechecks device, deployment generation and policy.
    public func attachStarted(_ handle: ExecutionHandle) async throws -> TerminalSession {
        _ = try account.credential()
        let run = try await client.execution(runID: handle.runID)
        guard run.ownerID == client.accountID, run.deviceID == client.deviceID, run.provider == handle.provider,
              run.terminalID == handle.terminalID,
              let saved = try store.get(ExecutionCheckpoint.self, namespace: namespace, key: handle.runID),
              !saved.closed, saved.handle == handle, let provider = providers[handle.provider] else { throw WorkbenchError.permission("Terminal attachment ownership") }
        return try await provider.attach(handle)
    }
    private func watch(_ handle: ExecutionHandle) async throws {
        guard watching[handle.runID] == nil, let provider = providers[handle.provider] else { return }
        let stream = try await provider.watch(handle)
        watching[handle.runID] = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { break }
                do { try await self?.record(runID: handle.runID, event: event) }
                catch { break } // Durable pending metadata remains; no command is replayed.
            }
            await self?.watchEnded(handle.runID)
        }
    }
    private func watchEnded(_ id: String) { watching.removeValue(forKey: id) }
    public func record(runID: String, event: ExecutionEvent) async throws {
        _ = try account.credential()
        guard let checkpoint = try store.get(ExecutionCheckpoint.self, namespace: namespace, key: runID), checkpoint.handle?.terminalID == event.terminalID else { throw WorkbenchError.permission("Execution observation ownership") }
        try enqueueObservation(runID: runID, revision: checkpoint.lastRevision ?? 0, event: event)
        observer?(runID, event)
        try await flushObservations(runID: runID)
    }
    private func enqueueObservation(runID: String, revision: Int, event: ExecutionEvent) throws {
        _ = try ExecutionObservation(state: event.state, terminalID: event.terminalID, workspaceChanged: event.needsConfirmation)
        let observation = PendingObservation(id: Identifiers.uuid7(), runID: runID, state: event.state, terminalID: event.terminalID, workspaceChanged: event.needsConfirmation, observedAt: event.observedAt, revision: revision)
        try store.put(observation, namespace: namespace + ":observations", key: observation.id)
        if var checkpoint = try store.get(ExecutionCheckpoint.self, namespace: namespace, key: runID) {
            if let time = event.observedAt { checkpoint.lastObservedAt = time }; try store.put(checkpoint, namespace: namespace, key: runID)
        }
    }
    public func flushObservations(runID: String) async throws {
        _ = try account.credential()
        let pending = try store.all(PendingObservation.self, namespace: namespace + ":observations").filter { $0.runID == runID }
        for var item in pending {
            let validated = try await client.execution(runID: runID) // Old deployment/expired policy never revives a run.
            guard validated.ownerID == client.accountID, validated.deviceID == client.deviceID, validated.terminalID == nil || validated.terminalID == item.terminalID else { throw WorkbenchError.permission("Execution observation ownership") }
            if item.attempted != true {
                item.revision = validated.revision; item.attempted = true
                try store.put(item, namespace: namespace + ":observations", key: item.id)
            }
            let observation = try ExecutionObservation(state: item.state, terminalID: item.terminalID, observedAt: item.observedAt ?? Date(), workspaceChanged: item.workspaceChanged)
            do {
                let result = try await client.observe(runID: runID, revision: item.revision, observation: observation, key: item.id)
                if var checkpoint = try store.get(ExecutionCheckpoint.self, namespace: namespace, key: runID) { checkpoint.lastRevision = Int(try result.requiredInteger("revision")); try store.put(checkpoint, namespace: namespace, key: runID) }
            }
            catch WorkbenchError.http(412, _) {
                let current = try await client.execution(runID: runID)
                if current.state == item.state, current.terminalID == item.terminalID, !item.workspaceChanged || current.needsConfirmation {
                    try store.removeDocument(namespace: namespace + ":observations", key: item.id); continue
                }
                // A new conditional attempt is persisted, never a blind overwrite.
                item.revision = current.revision; item.attempted = false
                let oldID = item.id; item.id = Identifiers.uuid7()
                try store.transaction { try store.removeDocument(namespace: namespace + ":observations", key: oldID); try store.put(item, namespace: namespace + ":observations", key: item.id) }
                throw WorkbenchError.conflict("Execution revision changed; observation retained for explicit retry")
            }
            try store.removeDocument(namespace: namespace + ":observations", key: item.id)
        }
    }
    public func close(runID: String) async throws {
        watching.removeValue(forKey: runID)?.cancel()
        guard var checkpoint = try store.get(ExecutionCheckpoint.self, namespace: namespace, key: runID), let handle = checkpoint.handle, let provider = providers[handle.provider] else { return }
        try await provider.close(handle); checkpoint.closed = true; try store.put(checkpoint, namespace: namespace, key: runID)
        try await record(runID: runID, event: ExecutionEvent(state: "ended", terminalID: handle.terminalID, observedAt: Date(), needsConfirmation: false))
    }
    public func detachTerminal(runID: String) async throws {
        guard let checkpoint = try store.get(ExecutionCheckpoint.self, namespace: namespace, key: runID), let handle = checkpoint.handle else { return }
        if let remote = providers[handle.provider] as? Vibe42Provider {
            await remote.detachAttachment(handle)
            // Keep the metadata watch and persisted handle. A detached view says
            // nothing about remote task completion and is not an ended event.
        } else { try await close(runID: runID) }
    }
    public func deactivate() async {
        for task in watching.values { task.cancel() }; watching = [:]
        for checkpoint in (try? store.all(ExecutionCheckpoint.self, namespace: namespace)) ?? [] {
            if let handle = checkpoint.handle, let provider = providers[handle.provider] { try? await provider.close(handle) }
        }
    }
    public func prepareBrief(runID: String, fields: JSONValue, key: String) async throws -> ReviewedExecutionBrief {
        let result = try await client.request(JSONValue.self, method: "POST", path: ["executions", runID, "brief"], body: fields, idempotencyKey: key).value
        let text = try result.requiredString("text"), hash = try result.requiredString("sha256")
        guard Self.hash(text) == hash else { throw WorkbenchError.conflict("Brief receipt hash mismatch") }
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let expires = formatter.date(from: try result.requiredString("expires_at")) else { throw WorkbenchError.invalid("Brief expiry") }
        return ReviewedExecutionBrief(runID: runID, text: text, sha256: hash, expiresAt: expires, requestBody: fields)
    }
    /// Called only after native preview. The receipt is refreshed to catch policy changes.
    public func sendReviewedBrief(_ brief: ReviewedExecutionBrief, confirmedSHA256: String, key: String) async throws {
        _ = try account.credential()
        guard confirmedSHA256 == brief.sha256, brief.expiresAt > Date(), let checkpoint = try store.get(ExecutionCheckpoint.self, namespace: namespace, key: brief.runID), !checkpoint.closed, let handle = checkpoint.handle, let provider = providers[handle.provider] as? Vibe42Provider else { throw WorkbenchError.permission("Reviewed brief or live Vibe42 run required") }
        let latest = try await prepareBrief(runID: brief.runID, fields: brief.requestBody, key: Identifiers.uuid7())
        guard latest.sha256 == brief.sha256 else { throw WorkbenchError.conflict("Brief/policy changed; preview again") }
        _ = try account.credential()
        try await provider.sendReviewedBrief(handle, text: latest.text, key: key)
    }
    public func reportIdentity(provider: Vibe42Provider, binding: ExecutionBinding, priorRevision: Int?, key: String) async throws -> JSONValue {
        _ = try account.credential()
        let listed = try await client.request(JSONValue.self, path: ["execution-identities"]).value
        let current = listed.object?["items"]?.array?.first(where: { $0.object?["provider"]?.string == "vibe42" })
        let revision = priorRevision ?? current?.object?["revision"]?.integer.map(Int.init)
        let result = try await client.request(JSONValue.self, method: "POST", path: ["execution-identities"], body: provider.verifiedIdentityReport(binding: binding), idempotencyKey: key, ifMatch: revision.map(String.init)).value
        try store.put(result, namespace: namespace + ":identity", key: "vibe42"); return result
    }
    public func retryPendingMetadata() async throws {
        let runs = Set(try store.all(PendingObservation.self, namespace: namespace + ":observations").map(\.runID))
        for run in runs { try await flushObservations(runID: run) }
    }
    private static func hash(_ value: String) -> String { SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined() }
}
