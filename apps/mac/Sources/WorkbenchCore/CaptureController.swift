import Foundation
@preconcurrency import AVFoundation
import ScreenCaptureKit
import CoreGraphics
import CoreMedia
import AppKit

public struct CapturePermissions: Sendable {
    public let screen: Bool
    public let microphone: AVAuthorizationStatus
    public let camera: AVAuthorizationStatus
    /// Read-only preflight. Never requests or opens a system permission prompt.
    public static func inspect() -> Self {
        Self(screen: CGPreflightScreenCaptureAccess(), microphone: AVCaptureDevice.authorizationStatus(for: .audio), camera: AVCaptureDevice.authorizationStatus(for: .video))
    }
}
public enum ScreenSource: Sendable, Equatable { case display(CGDirectDisplayID), window(CGWindowID) }
public struct CaptureSelection: Sendable, Equatable {
    public let screen: ScreenSource?
    public let systemAudio: Bool
    public let microphoneDeviceID: String?
    public let cameraDeviceID: String?
    public init(screen: ScreenSource?, systemAudio: Bool, microphoneDeviceID: String?, cameraDeviceID: String?) throws {
        guard screen != nil || cameraDeviceID != nil || microphoneDeviceID != nil, !systemAudio || screen != nil else { throw WorkbenchError.invalid("Select explicit sources; system audio requires a screen/window capture source") }
        self.screen = screen; self.systemAudio = systemAudio; self.microphoneDeviceID = microphoneDeviceID; self.cameraDeviceID = cameraDeviceID
    }
    public var sourceReferences: [RecordingTrackKind: String] {
        var sources: [RecordingTrackKind: String] = [:]
        if let screen {
            let reference: String
            switch screen { case .display(let id): reference = "display:\(id)"; case .window(let id): reference = "window:\(id)" }
            sources[.screen] = reference
            if systemAudio { sources[.systemAudio] = reference }
        }
        if let microphoneDeviceID { sources[.microphone] = microphoneDeviceID }
        if let cameraDeviceID { sources[.camera] = cameraDeviceID }
        return sources
    }
}
public struct NativeCaptureConsent: Sendable {
    fileprivate let sessionID: String
    fileprivate let selection: CaptureSelection
    fileprivate let at: Date
    /// The host calls this only from its native Start button, after showing sources.
    public static func confirmedByNativeHost(sessionID: String, selection: CaptureSelection) throws -> Self {
        try Identifiers.requireUUID7(sessionID); return Self(sessionID: sessionID, selection: selection, at: Date())
    }
}
public enum CaptureSignal: Sendable {
    case sample(RecordingTrackKind, nanoseconds: Int64)
    case idleScreen
    case trackDropped(RecordingTrackKind, reason: String)
    case interrupted(String)
    case diskPressure(availableBytes: Int64)
}

private final class CaptureRouter: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let sample: @Sendable (RecordingTrackKind, CMSampleBuffer) throws -> Void
    let signal: @Sendable (CaptureSignal) -> Void
    init(sample: @escaping @Sendable (RecordingTrackKind, CMSampleBuffer) throws -> Void, signal: @escaping @Sendable (CaptureSignal) -> Void) { self.sample = sample; self.signal = signal }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let kind: RecordingTrackKind
        switch type {
        case .screen:
            kind = .screen
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
               let statusRaw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: statusRaw) {
                if status == .idle { signal(.idleScreen); return }
                if status == .started { return }
                guard status == .complete else { signal(.interrupted("screen_frame_\(statusRaw)")); return }
            }
        case .audio: kind = .systemAudio
        case .microphone: kind = .microphone
        @unknown default: signal(.interrupted("unknown_capture_track")); return
        }
        consume(kind, sampleBuffer)
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { signal(.interrupted("screen_stream_stopped")) }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) { consume(output is AVCaptureAudioDataOutput ? .microphone : .camera, sampleBuffer) }
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let kind: RecordingTrackKind = output is AVCaptureAudioDataOutput ? .microphone : .camera
        signal(.trackDropped(kind, reason: kind == .camera ? "camera_sample_dropped" : "audio_sample_dropped"))
    }
    private func consume(_ kind: RecordingTrackKind, _ buffer: CMSampleBuffer) {
        do { try sample(kind, buffer); signal(.sample(kind, nanoseconds: try CaptureTime.nanoseconds(CMSampleBufferGetPresentationTimeStamp(buffer)))) }
        catch { signal(.interrupted("sample_or_encoder_failed")) }
    }
}

/// Owned by either the signed Agent or the main application for its full lifetime.
/// Foreground construction does not expose an IPC endpoint or bypass Agent trust.
@MainActor
public final class CaptureController {
    private let expectedHostBundleID: String
    private var stopping = false
    private let journal: RecordingJournal
    private var stream: SCStream?
    private var camera: AVCaptureSession?
    private var router: CaptureRouter?
    private var writers: [RecordingTrackKind: SegmentedTrackWriter] = [:]
    private var sessionID: String?
    private var sleepObserver: NSObjectProtocol?
    private var captureObservers: [NSObjectProtocol] = []
    private let captureQueue = DispatchQueue(label: "fde.capture.samples", qos: .userInitiated)
    private let cameraControl = DispatchQueue(label: "fde.capture.camera-control")
    private var healthTimer: Timer?
    public private(set) var state: RecordingState = .stopped
    public let health = CaptureHealthMonitor()
    public var onSignal: (@Sendable (CaptureSignal) -> Void)?
    public var queuedUploads: @Sendable () -> Int = { 0 }
    public var activeSessionID: String? { sessionID }

    public init(expectedAgentBundleID: String, journal: RecordingJournal) {
        self.expectedHostBundleID = expectedAgentBundleID; self.journal = journal
    }
    public init(expectedMainBundleID: String, journal: RecordingJournal) {
        self.expectedHostBundleID = expectedMainBundleID; self.journal = journal
    }
    public func start(manifest: RecordingManifest, consent: NativeCaptureConsent, segmentSeconds: Int = 60) async throws {
        guard Bundle.main.bundleIdentifier == expectedHostBundleID, !expectedHostBundleID.isEmpty else { throw WorkbenchError.permission("Capture may run only in its configured native host bundle") }
        guard !stopping, stream == nil, camera == nil, writers.isEmpty,
              [.stopped, .paused, .interrupted].contains(state) else { throw WorkbenchError.conflict("Capture already active") }
        guard consent.sessionID == manifest.id, (0..<30).contains(Date().timeIntervalSince(consent.at)) else { throw WorkbenchError.permission("Fresh native recording consent required") }
        let selection = consent.selection; let permissions = CapturePermissions.inspect()
        if selection.screen != nil && !permissions.screen { throw WorkbenchError.permission("Screen recording authorization unavailable; user must explicitly reauthorize") }
        if selection.microphoneDeviceID != nil && permissions.microphone != .authorized { throw WorkbenchError.permission("Microphone authorization unavailable") }
        if selection.cameraDeviceID != nil && permissions.camera != .authorized { throw WorkbenchError.permission("Camera authorization unavailable") }
        let enabled = Set([selection.screen != nil ? RecordingTrackKind.screen : nil, selection.systemAudio ? .systemAudio : nil, selection.microphoneDeviceID != nil ? .microphone : nil, selection.cameraDeviceID != nil ? .camera : nil].compactMap { $0 })
        guard Set(manifest.tracks.map(\.kind)) == enabled, manifest.tracks.allSatisfy({ selection.sourceReferences[$0.kind] == $0.sourceID }) else { throw WorkbenchError.invalid("Manifest tracks do not match selected sources") }
        health.reset(kinds: enabled)
        var writers: [RecordingTrackKind: SegmentedTrackWriter] = [:]
        for track in manifest.tracks { writers[track.kind] = try SegmentedTrackWriter(journal: journal, sessionID: manifest.id, track: track, segmentSeconds: segmentSeconds) }
        let fixedWriters = writers; let signal = onSignal; let journal = journal; let health = health
        let trackIDs = Dictionary(uniqueKeysWithValues: manifest.tracks.map { ($0.kind, $0.id) })
        let router = CaptureRouter(sample: { kind, sample in
            guard let writer = fixedWriters[kind] else { throw WorkbenchError.invalid("Unselected capture track") }
            let written = try writer.append(sample); health.receive(kind, sample: sample, written: written)
        }, signal: { [weak self] event in
            signal?(event)
            if case .idleScreen = event { health.markScreenIdle() }
            if case .trackDropped(let kind, let reason) = event {
                // Single-track frame drop under load logs a track gap without killing the session.
                try? journal.gap(sessionID: manifest.id, trackID: trackIDs[kind], reason: reason)
                return
            }
            if case .interrupted(let reason) = event {
                try? journal.gap(sessionID: manifest.id, trackID: nil, reason: reason)
                try? journal.setState(manifest.id, state: .interrupted)
                Task { @MainActor in
                    if let self, self.state == .recording { try? await self.stop(reason: reason) }
                }
            }
        })
        for writer in writers.values { writer.onFailure = { [weak self] _ in
            signal?(.interrupted("segment_sealing_failed")); try? journal.setState(manifest.id, state: .interrupted)
            Task { @MainActor in if let self, self.state == .recording { try? await self.stop(reason: "segment_sealing_failed") } }
        } }
        self.router = router; self.writers = writers; sessionID = manifest.id
        do {
            if let source = selection.screen {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                let filter: SCContentFilter
                let width: Int; let height: Int
                switch source {
                case .display(let id):
                    guard let display = content.displays.first(where: { $0.displayID == id }) else { throw WorkbenchError.unavailable("Selected display disappeared") }
                    filter = SCContentFilter(display: display, excludingWindows: []); width = display.width; height = display.height
                case .window(let id):
                    guard let window = content.windows.first(where: { $0.windowID == id }) else { throw WorkbenchError.unavailable("Selected window disappeared; full-screen fallback forbidden") }
                    filter = SCContentFilter(desktopIndependentWindow: window); width = Int(window.frame.width); height = Int(window.frame.height)
                }
                let configuration = SCStreamConfiguration()
                configuration.width = max(2, width / 2 * 2); configuration.height = max(2, height / 2 * 2)
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                configuration.queueDepth = 5; configuration.capturesAudio = selection.systemAudio
                configuration.excludesCurrentProcessAudio = true
                configuration.captureMicrophone = selection.microphoneDeviceID != nil
                configuration.microphoneCaptureDeviceID = selection.microphoneDeviceID
                let stream = SCStream(filter: filter, configuration: configuration, delegate: router)
                try stream.addStreamOutput(router, type: .screen, sampleHandlerQueue: captureQueue)
                if selection.systemAudio { try stream.addStreamOutput(router, type: .audio, sampleHandlerQueue: captureQueue) }
                if selection.microphoneDeviceID != nil { try stream.addStreamOutput(router, type: .microphone, sampleHandlerQueue: captureQueue) }
                self.stream = stream; try await stream.startCapture()
            }
            if selection.cameraDeviceID != nil || (selection.screen == nil && selection.microphoneDeviceID != nil) {
                let session = AVCaptureSession(); session.beginConfiguration()
                if let id = selection.cameraDeviceID {
                    let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external], mediaType: .video, position: .unspecified)
                    guard let device = discovery.devices.first(where: { $0.uniqueID == id }) else { throw WorkbenchError.unavailable("Selected camera disappeared") }
                    let input = try AVCaptureDeviceInput(device: device)
                    let output = AVCaptureVideoDataOutput(); output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(router, queue: captureQueue)
                    guard session.canAddInput(input), session.canAddOutput(output) else { throw WorkbenchError.unavailable("Camera configuration unsupported") }
                    session.addInput(input); session.addOutput(output)
                }
                if selection.screen == nil, let id = selection.microphoneDeviceID {
                    let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
                    guard let device = discovery.devices.first(where: { $0.uniqueID == id }) else { throw WorkbenchError.unavailable("Selected microphone disappeared") }
                    let input = try AVCaptureDeviceInput(device: device); let output = AVCaptureAudioDataOutput()
                    output.setSampleBufferDelegate(router, queue: captureQueue)
                    guard session.canAddInput(input), session.canAddOutput(output) else { throw WorkbenchError.unavailable("Microphone configuration unsupported") }
                    session.addInput(input); session.addOutput(output)
                }
                session.commitConfiguration(); camera = session
                for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
                    captureObservers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
                        Task { @MainActor in if let self, self.state == .recording { try? await self.stop(reason: "capture_device_interrupted") } }
                    })
                }
                await withCheckedContinuation { continuation in cameraControl.async { session.startRunning(); continuation.resume() } }
                guard session.isRunning else { throw WorkbenchError.unavailable("Camera did not start") }
            }
            try journal.setState(manifest.id, state: .recording); state = .recording
            sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in try? await self?.stop(reason: "system_sleep", pause: false) }
            }
            healthTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkDisk() }
            }
        } catch {
            try? await stop(reason: "capture_start_failed", pause: false); throw error
        }
    }
    public func stop(reason: String? = nil, pause: Bool = false) async throws {
        guard !stopping else { throw WorkbenchError.conflict("Capture is already sealing") }
        stopping = true; defer { stopping = false }
        guard stream != nil || camera != nil || !writers.isEmpty else {
            if state == .paused && !pause, let sessionID { state = .stopped; try journal.setState(sessionID, state: .stopped) }
            return
        }
        // Prevent simultaneous signal handlers from starting overlapping stop work.
        state = .interrupted
        healthTimer?.invalidate(); healthTimer = nil
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }; sleepObserver = nil
        for observer in captureObservers { NotificationCenter.default.removeObserver(observer) }; captureObservers = []
        var stopError: Error?
        if let stream { do { try await stream.stopCapture() } catch { stopError = error } }; stream = nil
        if let camera { await withCheckedContinuation { continuation in cameraControl.async { camera.stopRunning(); continuation.resume() } } }; camera = nil
        // Ensure capture callbacks already queued have been drained before sealing.
        await withCheckedContinuation { continuation in captureQueue.async { continuation.resume() } }
        for writer in writers.values { await writer.sealTail() }
        if let sessionID, try journal.manifest(sessionID).segments.contains(where: { $0.state == .corrupt || $0.state == .writing }) {
            stopError = stopError ?? WorkbenchError.unavailable("Some recording segments could not be sealed; originals retained")
        }
        writers = [:]; router = nil
        state = (reason != nil || stopError != nil) ? .interrupted : (pause ? .paused : .stopped)
        if let sessionID {
            if let reason { try journal.gap(sessionID: sessionID, trackID: nil, reason: reason) }
            try journal.setState(sessionID, state: state)
        }
        if let stopError { throw stopError }
    }
    private func checkDisk() {
        guard state == .recording else { return }
        let snapshot = health.snapshot(directory: journal.directory, queuedUploads: queuedUploads())
        if !snapshot.stalledTracks.isEmpty { Task { try? await stop(reason: "capture_sample_stalled") }; return }
        if let available = try? journal.directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, available < 512 * 1_048_576 {
            onSignal?(.diskPressure(availableBytes: available))
            Task { try? await stop(reason: "low_disk_space") }
        }
    }
}
