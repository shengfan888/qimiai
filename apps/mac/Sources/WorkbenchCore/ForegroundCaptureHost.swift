import Foundation
import AVFoundation
import CoreGraphics

/// Main-application-owned capture, independent of login, windows, and signed XPC.
/// A separate store avoids concurrent recovery or ownership changes by the Agent.
@MainActor public final class ForegroundCaptureHost {
    public let journal: RecordingJournal
    public let ownerID: String
    public let capture: CaptureController
    private var operationInProgress = false
    private var exportTasks: [String: Task<RecordingPlayback, Error>] = [:]
    public init(directory: URL, mainBundleID: String) throws {
        let store = try DurableStore(url: directory.appendingPathComponent("capture.sqlite"))
        journal = try RecordingJournal(store: store, directory: directory.appendingPathComponent("recordings"))
        ownerID = try RecordingJournal.localOwnerID(store: store)
        _ = try journal.recoverInterrupted(ownerID: ownerID)
        capture = CaptureController(expectedMainBundleID: mainBundleID, journal: journal)
    }
    public func sources() async throws -> NativeCaptureSources { try await NativeCaptureSources.inspect() }
    /// Invoked exclusively by the native permission button, never by refresh/startup.
    public func permission(_ kind: NativePermissionKind) async {
        switch kind {
        case .screen: _ = CGRequestScreenCaptureAccess()
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
        }
    }
    public func start(_ request: NativeRecordingRequest) async throws {
        guard !operationInProgress else { throw WorkbenchError.conflict("Recording operation in progress") }
        guard (0..<30).contains(Date().timeIntervalSince(request.confirmedAt)) else { throw WorkbenchError.permission("Native recording request expired") }
        operationInProgress = true; defer { operationInProgress = false }
        let selection = try request.selection()
        let manifest: RecordingManifest
        if let id = request.resumeSessionID {
            manifest = try owned(id)
            guard manifest.state == .paused, capture.activeSessionID == id else { throw WorkbenchError.conflict("Only the paused session can resume") }
        } else {
            guard [.stopped, .interrupted].contains(capture.state) else { throw WorkbenchError.conflict("Stop the current recording first") }
            manifest = try journal.prepare(ownerID: ownerID, sources: selection.sourceReferences)
        }
        try await capture.start(manifest: manifest, consent: NativeCaptureConsent.confirmedByNativeHost(sessionID: manifest.id, selection: selection))
    }
    public func stop(_ id: String, pause: Bool = false) async throws {
        _ = try owned(id)
        guard !operationInProgress, capture.activeSessionID == id else { throw WorkbenchError.conflict("Recording operation in progress or session inactive") }
        operationInProgress = true; defer { operationInProgress = false }
        try await capture.stop(pause: pause)
        if !pause {
            // Seal originals synchronously and return immediately; playable synthesis runs in background.
            scheduleBackgroundPlayback(id)
        }
    }
    private func scheduleBackgroundPlayback(_ id: String) {
        guard exportTasks[id] == nil else { return }
        let journal = journal, owner = ownerID
        let task = Task.detached(priority: .utility) { try await journal.playableCopy(sessionID: id, ownerID: owner) }
        exportTasks[id] = task
        Task { @MainActor [weak self] in
            _ = try? await task.value
            if self?.exportTasks[id] == task { self?.exportTasks[id] = nil }
        }
    }
    public func mark(_ id: String, text: String) throws -> RecordingMarker {
        _ = try owned(id)
        guard capture.activeSessionID == id, capture.state == .recording else { throw WorkbenchError.conflict("No active recording") }
        return try journal.mark(sessionID: id, text: text)
    }
    public func contains(_ id: String) -> Bool { (try? owned(id)) != nil }
    public func playback(_ id: String) async throws -> RecordingPlayback {
        _ = try owned(id)
        if let task = exportTasks[id] { return try await task.value }
        let journal = journal, owner = ownerID
        let task = Task.detached(priority: .userInitiated) { try await journal.playableCopy(sessionID: id, ownerID: owner) }
        exportTasks[id] = task; defer { exportTasks[id] = nil }
        return try await task.value
    }
    public func exportOriginals(_ id: String, to destination: URL) async throws -> NativeRecordingExport {
        _ = try owned(id)
        let journal = journal, owner = ownerID
        return try await Task.detached(priority: .utility) { try journal.exportCopy(sessionID: id, ownerID: owner, to: destination) }.value
    }
    public func snapshot() throws -> NativeAgentSnapshot {
        let manifests = try journal.store.all(RecordingManifest.self, namespace: "recordings").filter { $0.ownerID == ownerID }.sorted { $0.utcAnchor > $1.utcAnchor }
        let active = manifests.first { $0.id == capture.activeSessionID }
        let health = capture.health.snapshot(directory: journal.directory, queuedUploads: 0), now = CaptureTime.hostNow
        return NativeAgentSnapshot(status: AgentStatus(running: true, accountActive: false, pending: 0, sync: [], recordingState: capture.state, lastFailure: nil, cloudConfigured: false), pairings: [], activeSessionID: active?.id, activeSources: Dictionary(uniqueKeysWithValues: (active?.tracks ?? []).map { ($0.kind.rawValue, $0.sourceID) }), health: NativeRecordingHealth(availableDiskBytes: health.availableDiskBytes, queuedUploads: 0, tracks: health.tracks.map { kind, value in
            NativeTrackHealth(id: kind.rawValue, rms: value.rms, secondsSinceSample: value.lastArrivalNanoseconds.map { Double(max(0, now - $0)) / 1_000_000_000 }, secondsSinceWrite: value.lastWriteNanoseconds.map { Double(max(0, now - $0)) / 1_000_000_000 }, idleScreen: value.idleScreen, stalled: health.stalledTracks.contains(kind))
        }), recordings: manifests.map { NativeRecordingSummary(manifest: $0) })
    }
    public func shutdown() async throws {
        if let id = capture.activeSessionID, [.recording, .paused].contains(capture.state) { try await stop(id) }
        try journal.store.checkpoint()
    }
    private func owned(_ id: String) throws -> RecordingManifest {
        let value = try journal.manifest(id)
        guard value.ownerID == ownerID else { throw WorkbenchError.permission("Recording ownership") }
        return value
    }
}
