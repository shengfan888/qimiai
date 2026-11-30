import Foundation
import Security
import Darwin
import ScreenCaptureKit
import AVFoundation
import CoreGraphics

public struct AgentPairingConfiguration: Codable, Sendable {
    public var projectID: String
    public var directory: URL
    public var managedDirectory: URL
    public var bookmark: WorkspaceBookmark?
    public var mode: SyncMode
    public var policy: ScanPolicy
}
public struct AgentConfiguration: Codable, Sendable {
    public var backendURL: URL
    public var accountID: String?
    public var deviceID: String?
    public var stateDirectory: URL
    public var credentialService: String
    public var credentialAccessGroup: String?
    public var appGroupIdentifier: String?
    public var teamID: String?
    public var mainBundleID: String?
    public var agentBundleID: String
    public var machServiceName: String?
    public var requireSignedIPC: Bool
    public var allowLoopbackHTTP: Bool
    public var developmentCredentialEnvironment: String?
    public var developmentCredentialExpiresAt: Date?
    public var allowedObjectHosts: Set<String>
    public var pollSeconds: Double
    public var pairings: [AgentPairingConfiguration]
    /// A fresh nonce is issued only by the signed native enrollment/enable flow.
    /// It reopens a locally signed-out account once, never on ordinary restarts.
    public var enrollmentID: String?
    /// Absent in legacy enrolled configurations. Local capture never fabricates credentials.
    public var localCaptureOnly: Bool?
    public func validate() throws {
        if localCaptureOnly == true {
            guard requireSignedIPC, accountID == nil, deviceID == nil, enrollmentID == nil,
                  developmentCredentialEnvironment == nil, pairings.isEmpty else { throw WorkbenchError.permission("Local capture requires signed configuration without cloud identity") }
        } else {
            guard let deviceID, let accountID, !allowedObjectHosts.isEmpty else { throw WorkbenchError.invalid("Cloud Agent identity and object hosts required") }
            try Identifiers.requireUUID7(deviceID); try Identifiers.requireUUID7(accountID)
        }
        if let enrollmentID { try Identifiers.requireUUID7(enrollmentID); guard requireSignedIPC else { throw WorkbenchError.permission("Enrollment reset requires signed host configuration") } }
        guard !credentialService.isEmpty, !agentBundleID.isEmpty, (5...300).contains(pollSeconds), stateDirectory.isFileURL else { throw WorkbenchError.invalid("Agent configuration") }
        let loopback = ["127.0.0.1", "localhost", "::1"].contains(backendURL.host ?? "")
        guard backendURL.scheme == "https" || (allowLoopbackHTTP && loopback && backendURL.scheme == "http") else { throw WorkbenchError.permission("Backend origin") }
        if developmentCredentialEnvironment != nil || !requireSignedIPC {
            guard allowLoopbackHTTP && loopback else { throw WorkbenchError.permission("Unsigned/environment-credential mode is restricted to explicit loopback development") }
        }
        if requireSignedIPC {
            guard let teamID, let mainBundleID, let machServiceName, !machServiceName.isEmpty, let appGroupIdentifier, !appGroupIdentifier.isEmpty, let credentialAccessGroup, credentialAccessGroup.hasPrefix(teamID + ".") else { throw WorkbenchError.invalid("Production requires Team/Bundle/Mach service/App Group/Keychain group configuration") }
            try SignedPeerPolicy(teamID: teamID, bundleID: mainBundleID).validateRequirement()
            try SignedPeerPolicy(teamID: teamID, bundleID: agentBundleID).validateRequirement()
        }
    }
    public func forLocalCapture() throws -> Self {
        var result = self
        result.localCaptureOnly = true; result.accountID = nil; result.deviceID = nil
        result.enrollmentID = nil; result.developmentCredentialEnvironment = nil
        result.developmentCredentialExpiresAt = nil; result.pairings = []
        try result.validate(); return result
    }
}

private final class AgentInstanceLock {
    let descriptor: Int32
    init(directory: URL) throws {
        try FileDurability.makePrivateDirectory(directory)
        descriptor = open(directory.appendingPathComponent("agent.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw WorkbenchError.io("Agent lock", errno) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { Darwin.close(descriptor); throw WorkbenchError.conflict("An Agent already owns this state directory") }
    }
    deinit { flock(descriptor, LOCK_UN); Darwin.close(descriptor) }
}
public struct AgentStatus: Codable, Sendable {
    public let running: Bool
    public let accountActive: Bool
    public let pending: Int
    public let sync: [SyncStatus]
    public let recordingState: RecordingState
    public let lastFailure: String?
    public let cloudConfigured: Bool
}

/// Only real enrolled accounts construct these services. Local capture has none.
fileprivate final class AgentCloudServices {
    let account: AccountSession
    let client: BackendClient
    let sync: SyncCoordinator
    let recordingUpload: RecordingUploadPipeline
    let telemetry: DeviceTelemetryReporter
    let queue: QueueProcessor
    init(configuration: AgentConfiguration, credential: DeviceCredential, store: DurableStore,
         journal: RecordingJournal, load: @escaping @Sendable () throws -> DeviceCredential,
         clear: @escaping @Sendable () throws -> Void, transport: BackendClient.Transport?, objectTransport: BackendClient.Transport?) throws {
        let account = AccountSession(credential: credential, store: store, load: load, clear: clear); self.account = account
        client = try BackendClient(baseURL: configuration.backendURL, allowLoopbackHTTP: configuration.allowLoopbackHTTP, transport: transport, invalidCredential: { reason in try? await account.deactivate(reason: reason) }, credential: { try account.credential() })
        telemetry = DeviceTelemetryReporter(client: client, store: store)
        let upload = UploadPipeline(client: client, store: store, accountID: account.accountID, allowedObjectHosts: configuration.allowedObjectHosts, allowLoopbackHTTP: configuration.allowLoopbackHTTP, objectTransport: objectTransport)
        let sync = SyncCoordinator(client: client, store: store, upload: upload); self.sync = sync
        let recording = RecordingUploadPipeline(client: client, journal: journal, upload: upload); recordingUpload = recording
        queue = QueueProcessor(store: store, accountID: account.accountID, handlers: [
            "sync.upload": { try await sync.processUpload($0) },
            "sync.mutation": { try await sync.processMutation($0) },
            "recording.segment.upload": { payload in let segment = try JSONDecoder().decode(RecordingSegment.self, from: payload); try await recording.uploadSegment(sessionID: segment.sessionID, segmentID: segment.id) }
        ])
    }
}

@MainActor public final class AgentRuntime {
    public let configuration: AgentConfiguration
    public var account: AccountSession? { cloud?.account }
    public var client: BackendClient? { cloud?.client }
    public let store: DurableStore
    public var sync: SyncCoordinator? { cloud?.sync }
    public let journal: RecordingJournal
    public let capture: CaptureController
    public let localOwnerID: String
    private var cloud: AgentCloudServices?
    private let instanceLock: AgentInstanceLock
    private var worker: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var lastTelemetryScheduledAt: Date?
    private var listener: SignedAgentListener?
    private var ipc: AgentIPCImplementation?
    private var bootstrapped = false
    public private(set) var isRunning = false
    private var lastFailure: String?
    public init(configuration: AgentConfiguration, credential: DeviceCredential? = nil, loadCredential: (@Sendable () throws -> DeviceCredential)? = nil, clearCredential: (@Sendable () throws -> Void)? = nil, transport: BackendClient.Transport? = nil, objectTransport: BackendClient.Transport? = nil) throws {
        try configuration.validate()
        if configuration.localCaptureOnly == true {
            guard credential == nil, loadCredential == nil, clearCredential == nil else { throw WorkbenchError.permission("Local capture cannot receive cloud credentials") }
        } else {
            guard let credential, credential.accountID == configuration.accountID, credential.deviceID == configuration.deviceID,
                  loadCredential != nil, clearCredential != nil else { throw WorkbenchError.permission("Configured account/device differs from credential") }
        }
        if configuration.requireSignedIPC {
            try Self.validateOwnSignature(teamID: configuration.teamID!, bundleID: configuration.agentBundleID)
            guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: configuration.appGroupIdentifier!), WorkspacePreflight.contains(container.resolvingSymlinksInPath().path, configuration.stateDirectory.resolvingSymlinksInPath().path) else { throw WorkbenchError.permission("Agent state must be in its entitled App Group container") }
        }
        self.configuration = configuration
        instanceLock = try AgentInstanceLock(directory: configuration.stateDirectory)
        let store = try DurableStore(url: configuration.stateDirectory.appendingPathComponent("state.sqlite")); self.store = store
        localOwnerID = try RecordingJournal.localOwnerID(store: store)
        let journal = try RecordingJournal(store: store, directory: configuration.stateDirectory.appendingPathComponent("recordings")); self.journal = journal
        capture = CaptureController(expectedAgentBundleID: configuration.agentBundleID, journal: journal)
        if let credential, let loadCredential, let clearCredential {
            if let enrollmentID = configuration.enrollmentID,
               try store.get(String.self, namespace: "agent-enrollment", key: credential.accountID) != enrollmentID {
                guard credential.expiresAt > Date() else { throw WorkbenchError.permission("Enrollment credential expired") }
                try store.reactivateAccount(credential.accountID)
                try store.put(enrollmentID, namespace: "agent-enrollment", key: credential.accountID)
            }
            // A persisted cloud sign-out does not prevent opening the local recorder.
            if credential.expiresAt > Date(), try store.accountIsActive(credential.accountID) {
                let cloud = try AgentCloudServices(configuration: configuration, credential: credential, store: store, journal: journal,
                                                  load: loadCredential, clear: clearCredential, transport: transport, objectTransport: objectTransport)
                self.cloud = cloud
                capture.queuedUploads = { (try? store.pendingCount(accountID: credential.accountID)) ?? 0 }
                cloud.account.onDeactivate { [weak self, weak client = cloud.client] in client?.cancelRequests(); await self?.stopForRevocation() }
            }
        }
    }
    private static func validateOwnSignature(teamID: String, bundleID: String) throws {
        let policy = try SignedPeerPolicy(teamID: teamID, bundleID: bundleID)
        var code: SecCode?; var requirement: SecRequirement?
        guard Bundle.main.bundleIdentifier == bundleID,
              SecCodeCopySelf([], &code) == errSecSuccess,
              SecRequirementCreateWithString(policy.requirement as CFString, [], &requirement) == errSecSuccess,
              let code, let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { throw WorkbenchError.permission("Agent code signature does not match configured Team and Bundle ID") }
    }
    public func bootstrap() async throws {
        guard !bootstrapped else { return }
        _ = try journal.recoverInterrupted(ownerID: localOwnerID)
        if let cloud {
            _ = try cloud.account.credential()
            _ = try journal.recoverInterrupted(ownerID: cloud.account.accountID)
            try await cloud.sync.restore()
            for item in configuration.pairings {
                if try await !cloud.sync.contains(directory: item.directory, projectID: item.projectID) {
                    let pairing = try SyncPairing(accountID: cloud.account.accountID, deviceID: cloud.account.deviceID, projectID: item.projectID, directory: item.directory, managedDirectory: item.managedDirectory, bookmark: item.bookmark, policy: item.policy, mode: item.mode)
                    try await cloud.sync.pair(pairing)
                }
            }
        }
        bootstrapped = true
    }
    public func start() async throws {
        try await bootstrap(); guard !isRunning else { return }
        if configuration.requireSignedIPC {
            let ipc = AgentIPCImplementation(runtime: self); self.ipc = ipc
            let listener = try SignedAgentListener(machServiceName: configuration.machServiceName!, allowedMainApp: SignedPeerPolicy(teamID: configuration.teamID!, bundleID: configuration.mainBundleID!), implementation: ipc)
            listener.resume(); self.listener = listener
        }
        isRunning = true
        worker = Task { [weak self] in
            while let self, self.isRunning, !Task.isCancelled {
                do { try await self.tick() } catch { self.lastFailure = Self.failureCode(error) }
                do { try await Task.sleep(nanoseconds: UInt64(self.configuration.pollSeconds * 1_000_000_000)) } catch { break }
            }
        }
    }
    public func tick() async throws {
        try await bootstrap()
        guard let cloud else { return }
        do { _ = try cloud.account.credential() } catch { try await cloud.account.deactivate(reason: "credential_expired_or_changed"); throw error }
        scheduleTelemetry()
        try await cloud.account.verify(with: cloud.client)
        try journal.enqueueSealed(ownerID: cloud.account.accountID)
        var failure: Error?
        do { try await cloud.sync.cycle(forceScan: true) } catch { failure = error }
        for _ in 0..<8 {
            try Task.checkCancellation()
            do { if try await !cloud.queue.processNext() { break } } catch { failure = error; break }
        }
        for manifest in try store.all(RecordingManifest.self, namespace: "recordings") where manifest.ownerID == cloud.account.accountID && manifest.state != .prepared {
            try Task.checkCancellation()
            do { try await cloud.recordingUpload.synchronizeMetadata(sessionID: manifest.id) } catch { failure = error }
        }
        if let failure { throw failure }; lastFailure = nil
    }
    private func scheduleTelemetry() {
        guard let cloud else { return }
        let now = Date()
        guard telemetryTask == nil, lastTelemetryScheduledAt.map({ now.timeIntervalSince($0) >= 60 }) ?? true else { return }
        lastTelemetryScheduledAt = now
        telemetryTask = Task { [weak self] in
            guard let self else { return }; defer { self.telemetryTask = nil }
            do {
                let health = self.capture.health.snapshot(directory: self.configuration.stateDirectory, queuedUploads: try self.store.pendingCount(accountID: cloud.account.accountID))
                let conflicts = try? await cloud.sync.persistentConflictCount()
                let observation = try DeviceTelemetryObservation.measure(store: self.store, accountID: cloud.account.accountID, agentRunning: self.isRunning, recordingState: self.capture.state, health: health, syncConflictCount: conflicts)
                await cloud.telemetry.reportIfDue(observation, now: now)
            } catch { /* Measurement failure cannot stop sync or capture. */ }
        }
    }
    public func status() async throws -> AgentStatus {
        let available = try? requireCloud()
        return AgentStatus(running: isRunning, accountActive: available != nil,
                           pending: try available.map { try store.pendingCount(accountID: $0.account.accountID) } ?? 0,
                           sync: try await available?.sync.status() ?? [], recordingState: capture.state,
                           lastFailure: lastFailure, cloudConfigured: cloud != nil)
    }
    public func desktopSnapshot() async throws -> NativeAgentSnapshot {
        let available = try? requireCloud()
        let health = capture.health.snapshot(directory: configuration.stateDirectory, queuedUploads: try available.map { try store.pendingCount(accountID: $0.account.accountID) } ?? 0)
        let now = CaptureTime.hostNow
        let tracks = health.tracks.map { kind, track in NativeTrackHealth(id: kind.rawValue, rms: track.rms, secondsSinceSample: track.lastArrivalNanoseconds.map { max(0, Double(now - $0) / 1_000_000_000) }, secondsSinceWrite: track.lastWriteNanoseconds.map { max(0, Double(now - $0) / 1_000_000_000) }, idleScreen: track.idleScreen, stalled: health.stalledTracks.contains(kind)) }.sorted { $0.id < $1.id }
        let owners = accessibleRecordingOwners()
        let active = try capture.activeSessionID.map { try journal.manifest($0) }
        let visibleActive = active.flatMap { owners.contains($0.ownerID) ? $0 : nil }
        let activeSources = Dictionary(uniqueKeysWithValues: (visibleActive?.tracks ?? []).map { ($0.kind.rawValue, $0.sourceID) })
        let recordings = try store.all(RecordingManifest.self, namespace: "recordings").filter { owners.contains($0.ownerID) }
            .sorted { $0.utcAnchor > $1.utcAnchor }.prefix(1000).map {
                NativeRecordingSummary(manifest: $0, cloudSessionID: try RecordingUploadPipeline.serverSessionID(store: store, ownerID: $0.ownerID, sessionID: $0.id))
            }
        return NativeAgentSnapshot(status: try await status(), pairings: try await available?.sync.pairings() ?? [], activeSessionID: visibleActive?.id, activeSources: activeSources, health: NativeRecordingHealth(availableDiskBytes: health.availableDiskBytes, queuedUploads: health.queuedUploads, tracks: visibleActive == nil ? [] : tracks), recordings: recordings)
    }
    public func shutdown(forUpdate: Bool = false) async throws {
        isRunning = false; worker?.cancel(); worker = nil
        telemetryTask?.cancel(); telemetryTask = nil
        await cloud?.sync.stop()
        try await capture.stop(reason: forUpdate ? "application_update" : "agent_shutdown")
        listener?.invalidate(); listener = nil; ipc = nil
        try store.put(Date(), namespace: "agent-checkpoints", key: forUpdate ? "prepared-update" : "shutdown"); try store.checkpoint()
    }
    private func stopForRevocation() async {
        guard let removed = cloud else { return }
        cloud = nil
        telemetryTask?.cancel(); telemetryTask = nil
        await removed.sync.stop()
        if let id = capture.activeSessionID, (try? journal.manifest(id).ownerID) == removed.account.accountID {
            try? await capture.stop(reason: "cloud_device_revoked")
        }
        capture.queuedUploads = { 0 }
        // The signed local recorder remains available; cloud-owned material stays bound.
        try? store.checkpoint()
    }
    fileprivate func requireCloud() throws -> AgentCloudServices {
        guard let cloud else { throw WorkbenchError.permission("Cloud synchronization requires an enrolled account") }
        _ = try cloud.account.credential(); return cloud
    }
    private func accessibleRecordingOwners() -> Set<String> {
        var result: Set<String> = [localOwnerID]
        if let cloud, (try? cloud.account.credential()) != nil { result.insert(cloud.account.accountID) }
        return result
    }
    func startRecording(_ request: NativeRecordingRequest) async throws -> RecordingManifest {
        guard configuration.requireSignedIPC else { throw WorkbenchError.permission("Recording requires the signed Agent configuration") }
        // No network call belongs on the capture path. Cloud-owned recordings still
        // require their local credential gate; local-only recordings have no account.
        let ownerID: String
        if let cloud { _ = try cloud.account.credential(); ownerID = cloud.account.accountID }
        else { ownerID = localOwnerID }
        guard Date().timeIntervalSince(request.confirmedAt) >= 0, Date().timeIntervalSince(request.confirmedAt) < 30 else { throw WorkbenchError.permission("Native recording request expired") }
        let selection = try request.selection()
        let manifest: RecordingManifest
        if let resume = request.resumeSessionID {
            manifest = try journal.manifest(resume)
            guard accessibleRecordingOwners().contains(manifest.ownerID), manifest.state == .paused, capture.activeSessionID == resume else { throw WorkbenchError.permission("Only this active paused session can resume") }
        } else {
            guard capture.state != .paused else { throw WorkbenchError.conflict("Resume or stop the paused session first") }
            manifest = try journal.prepare(ownerID: ownerID, sources: selection.sourceReferences)
        }
        try await capture.start(manifest: manifest, consent: NativeCaptureConsent.confirmedByNativeHost(sessionID: manifest.id, selection: selection))
        return try journal.manifest(manifest.id)
    }
    fileprivate func stopRecording(_ id: String, pause: Bool = false) async throws {
        let manifest = try journal.manifest(id)
        // Stopping remains possible while the account's revocation callback seals
        // its active media; this grants no read, resume, export or upload authority.
        guard accessibleRecordingOwners().contains(manifest.ownerID) || manifest.ownerID == configuration.accountID else { throw WorkbenchError.permission("Recording ownership") }
        guard capture.activeSessionID == id else { throw WorkbenchError.conflict("Recording is not the active native session") }
        try await capture.stop(pause: pause)
    }
    fileprivate func markRecording(_ request: NativeRecordingMarkRequest) throws -> RecordingMarker {
        try request.validate()
        let manifest = try journal.manifest(request.sessionID)
        guard capture.activeSessionID == manifest.id, capture.state == .recording,
              accessibleRecordingOwners().contains(manifest.ownerID) else { throw WorkbenchError.permission("Only the active owned recording can be marked") }
        return try journal.mark(sessionID: manifest.id, text: request.text)
    }
    fileprivate func exportRecording(_ request: NativeRecordingExportRequest) async throws -> NativeRecordingExport {
        try request.validate()
        let manifest = try journal.manifest(request.sessionID)
        guard accessibleRecordingOwners().contains(manifest.ownerID) else { throw WorkbenchError.permission("Recording ownership") }
        var stale = false
        let destination = try URL(resolvingBookmarkData: request.transferBookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        defer { destination.stopAccessingSecurityScopedResource() }
        guard !stale else { throw WorkbenchError.permission("Please select the export directory again") }
        let journal = journal
        return try await Task.detached(priority: .utility) {
            try journal.exportCopy(sessionID: request.sessionID, ownerID: manifest.ownerID, to: destination)
        }.value
    }
    static func failureCode(_ error: Error) -> String {
        if case WorkbenchError.http(let status, let code) = error { return "http_\(status):\(code)" }
        if error is CancellationError { return "cancelled" }
        return String(describing: type(of: error)) // Never log tokens, media, prompts or arbitrary server bodies.
    }
}

public struct NativeRecordingRequest: Codable, Sendable {
    public let displayID: UInt32?
    public let windowID: UInt32?
    public let systemAudio: Bool
    public let microphoneDeviceID: String?
    public let cameraDeviceID: String?
    public let confirmedAt: Date
    public let resumeSessionID: String?
    public init(displayID: UInt32?, windowID: UInt32?, systemAudio: Bool, microphoneDeviceID: String?, cameraDeviceID: String?, confirmedAt: Date, resumeSessionID: String? = nil) {
        self.displayID = displayID; self.windowID = windowID; self.systemAudio = systemAudio; self.microphoneDeviceID = microphoneDeviceID; self.cameraDeviceID = cameraDeviceID; self.confirmedAt = confirmedAt; self.resumeSessionID = resumeSessionID
    }
    func selection() throws -> CaptureSelection {
        guard displayID == nil || windowID == nil else { throw WorkbenchError.invalid("Choose one screen source") }
        return try CaptureSelection(screen: displayID.map(ScreenSource.display) ?? windowID.map(ScreenSource.window), systemAudio: systemAudio, microphoneDeviceID: microphoneDeviceID, cameraDeviceID: cameraDeviceID)
    }
}
@MainActor private final class AgentIPCImplementation: NSObject, WorkbenchAgentProtocol {
    private weak var runtime: AgentRuntime?
    init(runtime: AgentRuntime) { self.runtime = runtime }
    nonisolated func desktopStatus(withReply reply: @escaping (Data?, NSError?) -> Void) {
        Task { @MainActor in do { guard let runtime else { throw WorkbenchError.unavailable("Agent stopped") }; reply(try JSONEncoder().encode(await runtime.desktopSnapshot()), nil) } catch { reply(nil, error as NSError) } }
    }
    nonisolated func pairWorkspace(_ data: Data, withReply reply: @escaping (Data?, NSError?) -> Void) {
        Task { @MainActor in do {
            guard let runtime, data.count <= 65_536 else { throw WorkbenchError.invalid("Pair request") }
            let request = try JSONDecoder().decode(NativePairingRequest.self, from: data); try request.validate()
            let cloud = try runtime.requireCloud()
            guard request.accountID == cloud.account.accountID else { throw WorkbenchError.permission("Bookmark account") }
            var stale = false
            let selected = try URL(resolvingBookmarkData: request.transferBookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
            defer { selected.stopAccessingSecurityScopedResource() }
            guard !stale else { throw WorkbenchError.permission("请重新选择资料目录。") }
            let bookmark = try WorkspaceBookmark.create(directory: selected, accountID: request.accountID, projectID: request.projectID)
            var recoverySelection: URL?
            if let data = request.recoveryTransferBookmark {
                recoverySelection = try URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
                guard !stale else { recoverySelection?.stopAccessingSecurityScopedResource(); throw WorkbenchError.permission("请重新选择保全目录。") }
            }
            defer { recoverySelection?.stopAccessingSecurityScopedResource() }
            if let id = request.renewPairingID {
                let recoveryBookmark = try recoverySelection.map { try WorkspaceBookmark.create(directory: $0, accountID: request.accountID, projectID: request.projectID) }
                try await cloud.sync.renewBookmark(pairingID: id, bookmark: bookmark, managedBookmark: recoveryBookmark); reply(Data(), nil); return
            }
            let directory = recoverySelection?.appendingPathComponent(".fde-workbench-\(Identifiers.uuid7())") ?? runtime.configuration.stateDirectory.appendingPathComponent("paired-materials/\(Identifiers.uuid7())")
            try FileDurability.makePrivateDirectory(directory)
            let recoveryBookmark = try recoverySelection.map { _ in try WorkspaceBookmark.create(directory: directory, accountID: request.accountID, projectID: request.projectID) }
            let pairing = try SyncPairing(accountID: cloud.account.accountID, deviceID: cloud.account.deviceID, projectID: request.projectID, directory: selected, managedDirectory: directory, bookmark: bookmark, mode: request.mode, managedBookmark: recoveryBookmark)
            try await cloud.sync.pair(pairing); reply(try JSONEncoder().encode(pairing), nil)
        } catch { reply(nil, error as NSError) } }
    }
    nonisolated func restoreConflict(_ data: Data, withReply reply: @escaping (Data?, NSError?) -> Void) {
        Task { @MainActor in do {
            guard let runtime, data.count <= 8192 else { throw WorkbenchError.invalid("Restore request") }
            let request = try JSONDecoder().decode(NativeConflictRestoreRequest.self, from: data); try request.validate()
            let cloud = try runtime.requireCloud()
            try await cloud.sync.restorePreserved(pairingID: request.pairingID, conflictID: request.conflictID, newPath: request.newPath); reply(Data(), nil)
        } catch { reply(nil, error as NSError) } }
    }
    nonisolated func synchronizeNow(withReply reply: @escaping (Data?, NSError?) -> Void) {
        Task { @MainActor in do { guard let runtime else { throw WorkbenchError.unavailable("Agent stopped") }; _ = try runtime.requireCloud(); try await runtime.tick(); reply(Data(), nil) } catch { reply(nil, error as NSError) } }
    }
    nonisolated func deactivateAccount(withReply reply: @escaping (Data?, NSError?) -> Void) {
        Task { @MainActor in do { guard let runtime else { throw WorkbenchError.unavailable("Agent stopped") }; try await runtime.account?.deactivate(reason: "native_sign_out"); reply(Data(), nil) } catch { reply(nil, error as NSError) } }
    }
    nonisolated func captureSources(withReply reply: @escaping (Data?, NSError?) -> Void) {
        Task { @MainActor in do { guard runtime != nil else { throw WorkbenchError.unavailable("Agent stopped") }; reply(try JSONEncoder().encode(await NativeCaptureSources.inspect()), nil) } catch { reply(nil, error as NSError) } }
    }
    nonisolated func requestCapturePermission(_ data: Data, withReply reply: @escaping (Data?, NSError?) -> Void) {
        Task { @MainActor in do {
            guard runtime != nil, data.count <= 1024 else { throw WorkbenchError.invalid("Permission request") }
            let request = try JSONDecoder().decode(NativePermissionRequest.self, from: data); try request.validate()
            switch request.kind {
            case .screen: _ = CGRequestScreenCaptureAccess()
            case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
            case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
            }
            reply(Data(), nil)
        } catch { reply(nil, error as NSError) } }
    }
    nonisolated func synchronizationStatus(withReply reply: @escaping (Data?, NSError?) -> Void) { Task { @MainActor in do { guard let runtime else { throw WorkbenchError.unavailable("Agent stopped") }; reply(try JSONEncoder().encode(await runtime.status()), nil) } catch { reply(nil, error as NSError) } } }
    nonisolated func recordingStatus(withReply reply: @escaping (Data?, NSError?) -> Void) { synchronizationStatus(withReply: reply) }
    nonisolated func startRecording(_ validatedNativeRequest: Data, withReply reply: @escaping (Data?, NSError?) -> Void) {
        Task { @MainActor in do { guard let runtime, validatedNativeRequest.count <= 65_536 else { throw WorkbenchError.invalid("Recording request") }; let request = try JSONDecoder().decode(NativeRecordingRequest.self, from: validatedNativeRequest); reply(try JSONEncoder().encode(await runtime.startRecording(request)), nil) } catch { reply(nil, error as NSError) } }
    }
    nonisolated func stopRecording(_ sessionID: String, withReply reply: @escaping (Data?, NSError?) -> Void) { Task { @MainActor in do { guard let runtime else { throw WorkbenchError.unavailable("Agent stopped") }; try await runtime.stopRecording(sessionID); reply(Data(), nil) } catch { reply(nil, error as NSError) } } }
    nonisolated func pauseRecording(_ sessionID: String, withReply reply: @escaping (Data?, NSError?) -> Void) { Task { @MainActor in do { guard let runtime else { throw WorkbenchError.unavailable("Agent stopped") }; try await runtime.stopRecording(sessionID, pause: true); reply(Data(), nil) } catch { reply(nil, error as NSError) } } }
    nonisolated func markRecording(_ data: Data, withReply reply: @escaping (Data?, NSError?) -> Void) {
        Task { @MainActor in do {
            guard let runtime, data.count <= 8192 else { throw WorkbenchError.invalid("Recording marker request") }
            let request = try JSONDecoder().decode(NativeRecordingMarkRequest.self, from: data)
            reply(try JSONEncoder().encode(runtime.markRecording(request)), nil)
        } catch { reply(nil, error as NSError) } }
    }
    nonisolated func exportRecording(_ data: Data, withReply reply: @escaping (Data?, NSError?) -> Void) {
        Task { @MainActor in do {
            guard let runtime, data.count <= 65_536 else { throw WorkbenchError.invalid("Recording export request") }
            let request = try JSONDecoder().decode(NativeRecordingExportRequest.self, from: data)
            reply(try JSONEncoder().encode(await runtime.exportRecording(request)), nil)
        } catch { reply(nil, error as NSError) } }
    }
    nonisolated func prepareForUpdate(withReply reply: @escaping (Data?, NSError?) -> Void) { Task { @MainActor in do { guard let runtime else { throw WorkbenchError.unavailable("Agent stopped") }; try await runtime.shutdown(forUpdate: true); reply(Data(), nil) } catch { reply(nil, error as NSError) } } }
}
