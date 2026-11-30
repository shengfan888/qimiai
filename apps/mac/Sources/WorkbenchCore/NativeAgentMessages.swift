import Foundation
import ScreenCaptureKit
import AVFoundation

public struct NativeAgentSnapshot: Codable, Sendable {
    public let status: AgentStatus
    public let pairings: [SyncPairing]
    public let activeSessionID: String?
    public let activeSources: [String: String]
    public let health: NativeRecordingHealth
    public let recordings: [NativeRecordingSummary]
}
public struct NativeRecordingSummary: Codable, Sendable, Identifiable {
    public let id: String
    public let state: RecordingState
    public let startedAt: Date
    public let segmentCount: Int
    public let localBytes: Int64
    public let localOnly: Bool
    public let markers: [RecordingMarker]
    public let cloudSessionID: String?
    init(manifest: RecordingManifest, cloudSessionID: String? = nil) {
        self.cloudSessionID = cloudSessionID
        id = manifest.id; state = manifest.state; startedAt = manifest.utcAnchor
        segmentCount = manifest.segments.count
        localBytes = manifest.segments.filter { $0.state != .localRemoved }.reduce(0) { $0 + ($1.size ?? 0) }
        localOnly = RecordingJournal.isLocalOwner(manifest.ownerID); markers = manifest.markers ?? []
    }
}
public struct NativeRecordingMarkRequest: Codable, Sendable {
    public let sessionID: String
    public let text: String
    public let confirmedAt: Date
    public init(sessionID: String, text: String) { self.sessionID = sessionID; self.text = text; confirmedAt = Date() }
    func validate() throws {
        try fresh(confirmedAt); try Identifiers.requireUUID7(sessionID)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 2048 else { throw WorkbenchError.invalid("Recording marker text") }
    }
}
public struct NativeRecordingExportRequest: Codable, Sendable {
    public let sessionID: String
    public let transferBookmark: Data
    public let confirmedAt: Date
    public init(sessionID: String, directory: URL) throws {
        self.sessionID = sessionID; confirmedAt = Date()
        transferBookmark = try directory.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }
    func validate() throws {
        try fresh(confirmedAt); try Identifiers.requireUUID7(sessionID)
        guard !transferBookmark.isEmpty, transferBookmark.count <= 48_000 else { throw WorkbenchError.invalid("Export bookmark") }
    }
}
public struct NativeRecordingExport: Codable, Sendable {
    public let sessionID: String
    public let directory: URL
    public let fileCount: Int
}
public struct NativeRecordingHealth: Codable, Sendable {
    public let availableDiskBytes: Int64?
    public let queuedUploads: Int
    public let tracks: [NativeTrackHealth]
}
public struct NativeTrackHealth: Codable, Sendable, Identifiable {
    public let id: String
    public let rms: Double?
    public let secondsSinceSample: Double?
    public let secondsSinceWrite: Double?
    public let idleScreen: Bool
    public let stalled: Bool
}
public struct NativePairingRequest: Codable, Sendable {
    public let accountID: String
    public let projectID: String
    public let transferBookmark: Data
    public let recoveryTransferBookmark: Data?
    public let renewPairingID: String?
    public let mode: SyncMode
    public let confirmedAt: Date
    public init(directory: URL, accountID: String, projectID: String, mode: SyncMode, renewPairingID: String? = nil, recoveryDirectory: URL? = nil) throws {
        self.accountID = accountID; self.projectID = projectID; self.mode = mode; self.renewPairingID = renewPairingID
        // Inter-process grants use an implicit-scope bookmark. The receiving Agent
        // creates its own persistent explicit-scope bookmark after resolving this.
        transferBookmark = try directory.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        recoveryTransferBookmark = try recoveryDirectory?.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        confirmedAt = Date()
    }
    func validate() throws { try fresh(confirmedAt); try Identifiers.requireUUID7(projectID); if let renewPairingID { try Identifiers.requireUUID7(renewPairingID) }; guard transferBookmark.count + (recoveryTransferBookmark?.count ?? 0) <= 48_000 else { throw WorkbenchError.invalid("Bookmark size") } }
}
public struct NativeConflictRestoreRequest: Codable, Sendable {
    public let pairingID: String
    public let conflictID: String
    public let newPath: String
    public let confirmedAt: Date
    public init(pairingID: String, conflictID: String, newPath: String) { self.pairingID = pairingID; self.conflictID = conflictID; self.newPath = newPath; confirmedAt = Date() }
    func validate() throws { try fresh(confirmedAt); try Identifiers.requireUUID7(pairingID); try Identifiers.requireUUID7(conflictID); guard !newPath.isEmpty, newPath.utf8.count <= 4096 else { throw WorkbenchError.invalid("Restore path") } }
}
public enum NativePermissionKind: String, Codable, Sendable, CaseIterable { case screen, microphone, camera }
public struct NativePermissionRequest: Codable, Sendable {
    public let kind: NativePermissionKind
    public let confirmedAt: Date
    public init(kind: NativePermissionKind) { self.kind = kind; confirmedAt = Date() }
    func validate() throws { try fresh(confirmedAt) }
}
private func fresh(_ date: Date) throws { guard (0..<30).contains(Date().timeIntervalSince(date)) else { throw WorkbenchError.permission("Fresh native confirmation required") } }

public struct NativeCaptureSource: Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let kind: String
}
public struct NativeCaptureSources: Codable, Sendable {
    public let screenAllowed: Bool
    public let microphoneStatus: String
    public let cameraStatus: String
    public let sources: [NativeCaptureSource]
    public static func inspect() async throws -> Self {
        let permissions = CapturePermissions.inspect()
        var sources: [NativeCaptureSource] = []
        // SCShareableContent may request access on an unapproved process. Never call
        // it until read-only preflight confirms this Agent already has permission.
        if permissions.screen {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            sources += content.displays.map { NativeCaptureSource(id: String($0.displayID), name: "显示器 \($0.displayID) · \($0.width) × \($0.height)", kind: "display") }
            sources += content.windows.filter { $0.owningApplication != nil }.map { NativeCaptureSource(id: String($0.windowID), name: "\($0.owningApplication?.applicationName ?? "窗口") · \($0.title ?? "无标题")", kind: "window") }
        }
        if permissions.microphone == .authorized {
            sources += AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices.map { NativeCaptureSource(id: $0.uniqueID, name: $0.localizedName, kind: "microphone") }
        }
        if permissions.camera == .authorized {
            sources += AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices.map { NativeCaptureSource(id: $0.uniqueID, name: $0.localizedName, kind: "camera") }
        }
        func status(_ value: AVAuthorizationStatus) -> String { switch value { case .authorized: return "authorized"; case .denied: return "denied"; case .restricted: return "restricted"; default: return "not_determined" } }
        return Self(screenAllowed: permissions.screen, microphoneStatus: status(permissions.microphone), cameraStatus: status(permissions.camera), sources: sources)
    }
}
