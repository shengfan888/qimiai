import Foundation
@preconcurrency import AVFoundation
import CryptoKit

public struct RecordingPlayback: Codable, Sendable {
    public struct Marker: Codable, Sendable {
        public let id: String
        public let text: String
        public let seconds: Double
    }
    public let url: URL
    public let durationSeconds: Double
    public let mimeType: String
    public let markers: [Marker]
    let fingerprint: String
}

/// A shared host-clock timeline keeps tracks and markers aligned and removes only
/// deliberate pauses. Missing media remains a gap rather than shifting other tracks.
struct RecordingTimeline {
    let origin: Int64
    let pauses: [RecordingPause]
    init(_ manifest: RecordingManifest) throws {
        guard let origin = manifest.segments.map(\.startNanoseconds).min() else { throw WorkbenchError.unavailable("No recorded media") }
        self.origin = origin; pauses = manifest.pauses ?? []
        var previous: Int64 = 0
        for pause in pauses {
            guard let end = pause.endNanoseconds, end >= pause.startNanoseconds, pause.startNanoseconds >= previous else { throw WorkbenchError.invalid("Recording pause timeline") }
            previous = end
        }
    }
    func nanoseconds(at hostTime: Int64) -> Int64 {
        let removed = pauses.reduce(Int64(0)) { sum, pause in
            sum + max(0, min(hostTime, pause.endNanoseconds ?? hostTime) - max(origin, pause.startNanoseconds))
        }
        return max(0, hostTime - origin - removed)
    }
    func time(at hostTime: Int64) -> CMTime { CMTime(value: nanoseconds(at: hostTime), timescale: 1_000_000_000) }
}

public extension RecordingJournal {
    /// Derived playback never replaces or deletes the independently sealed originals.
    /// This method is serialized by the foreground host and retries only on user action.
    func playableCopy(sessionID: String, ownerID: String) async throws -> RecordingPlayback {
        let manifest = try manifest(sessionID)
        guard manifest.ownerID == ownerID else { throw WorkbenchError.permission("Recording playback ownership") }
        guard [.stopped, .interrupted].contains(manifest.state),
              !manifest.segments.isEmpty,
              manifest.segments.allSatisfy({ [.sealed, .cloudConfirmed].contains($0.state) }) else {
            throw WorkbenchError.unavailable("Stop and seal all media before playback; originals retained")
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let fingerprint = SHA256.hash(data: try encoder.encode(manifest)).map { String(format: "%02x", $0) }.joined()
        let outputDirectory = directory.appendingPathComponent(sessionID)
        let descriptor = outputDirectory.appendingPathComponent("playback.json")
        if let data = try? Data(contentsOf: descriptor), let saved = try? JSONDecoder().decode(RecordingPlayback.self, from: data),
           saved.fingerprint == fingerprint, saved.url.deletingLastPathComponent() == outputDirectory,
           FileManager.default.fileExists(atPath: saved.url.path) { return saved }
        let timeline = try RecordingTimeline(manifest)
        let composition = AVMutableComposition()
        var audioInputs: [AVMutableAudioMixInputParameters] = []
        var videos: [(RecordingTrackKind, AVMutableCompositionTrack, CGSize, CGAffineTransform)] = []
        for track in manifest.tracks {
            let video = track.kind == .screen || track.kind == .camera
            let type: AVMediaType = video ? .video : .audio
            guard let destination = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw WorkbenchError.unavailable("Cannot compose recording track") }
            let segments = manifest.segments.filter { $0.trackID == track.id }.sorted { $0.sequence < $1.sequence }
            guard !segments.isEmpty else { throw WorkbenchError.unavailable("Selected source produced no media; originals retained") }
            for segment in segments {
                let expected = directory.appendingPathComponent(sessionID).appendingPathComponent(track.id).appendingPathComponent("\(segment.sequence)-\(segment.id).mov").standardizedFileURL
                guard segment.localURL.standardizedFileURL == expected, segment.localURL.resolvingSymlinksInPath() == expected,
                      try FileDurability.sha256(segment.localURL) == segment.sha256 else { throw WorkbenchError.conflict("Recorded media changed; originals retained") }
                let asset = AVURLAsset(url: segment.localURL)
                guard let source = try await asset.loadTracks(withMediaType: type).first else { throw WorkbenchError.unavailable("Recorded media is not playable") }
                let range = try await source.load(.timeRange)
                guard range.duration.isNumeric, range.duration > .zero else { throw WorkbenchError.unavailable("Recorded media is empty") }
                guard let end = segment.endNanoseconds, end > segment.startNanoseconds else { throw WorkbenchError.invalid("Recorded media duration is unknown") }
                let start = timeline.time(at: segment.startNanoseconds)
                let plannedDuration = timeline.time(at: end) - start
                let mediaDuration = CMTimeMinimum(range.duration, plannedDuration)
                guard mediaDuration > .zero else { throw WorkbenchError.invalid("Recorded media duration is empty") }
                try destination.insertTimeRange(CMTimeRange(start: range.start, duration: mediaDuration), of: source, at: start)
                if video && plannedDuration > mediaDuration {
                    // ScreenCaptureKit emits no frames while the display is idle.
                    // Hold its last frame through the recorded interval, not black.
                    let lastFrame = CMTimeMinimum(mediaDuration, CMTime(value: 1, timescale: 30))
                    destination.scaleTimeRange(CMTimeRange(start: start + mediaDuration - lastFrame, duration: lastFrame), toDuration: lastFrame + plannedDuration - mediaDuration)
                }
                if video && !videos.contains(where: { $0.0 == track.kind }) {
                    let size = try await source.load(.naturalSize), transform = try await source.load(.preferredTransform)
                    videos.append((track.kind, destination, size, transform))
                }
            }
            if !video {
                let parameters = AVMutableAudioMixInputParameters(track: destination)
                audioInputs.append(parameters)
            }
        }
        let hasVideo = !videos.isEmpty
        let final = outputDirectory.appendingPathComponent(hasVideo ? "playback.mp4" : "playback.m4a")
        let temporary = outputDirectory.appendingPathComponent("playback-\(UUID().uuidString)." + (hasVideo ? "mp4" : "m4a"))
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: hasVideo ? AVAssetExportPresetHighestQuality : AVAssetExportPresetAppleM4A) else { throw WorkbenchError.unavailable("Playback encoder unavailable") }
        if !audioInputs.isEmpty {
            for input in audioInputs { input.setVolume(1 / Float(audioInputs.count), at: .zero) }
            let mix = AVMutableAudioMix(); mix.inputParameters = audioInputs; exporter.audioMix = mix
        }
        if hasVideo {
            // Screen is the main frame; an explicitly selected camera is picture-in-picture.
            videos.sort { $0.0 == .screen && $1.0 != .screen }
            let main = videos[0]
            let bounds = CGRect(origin: .zero, size: main.2).applying(main.3)
            let renderSize = CGSize(width: max(2, abs(bounds.width)), height: max(2, abs(bounds.height)))
            var layers: [AVMutableVideoCompositionLayerInstruction] = []
            for (index, video) in videos.enumerated() {
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video.1)
                let rect = CGRect(origin: .zero, size: video.2).applying(video.3)
                var transform = video.3.concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                if index > 0 {
                    let scale = min(renderSize.width * 0.25 / abs(rect.width), renderSize.height * 0.25 / abs(rect.height))
                    transform = transform.concatenating(CGAffineTransform(scaleX: scale, y: scale)).concatenating(CGAffineTransform(translationX: renderSize.width - abs(rect.width) * scale - 16, y: 16))
                }
                layer.setTransform(transform, at: .zero); layers.insert(layer, at: 0)
            }
            let instruction = AVMutableVideoCompositionInstruction(); instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration); instruction.layerInstructions = layers
            let video = AVMutableVideoComposition(); video.renderSize = renderSize; video.frameDuration = CMTime(value: 1, timescale: 30); video.instructions = [instruction]
            exporter.videoComposition = video
        }
        try await exporter.export(to: temporary, as: hasVideo ? .mp4 : .m4a)
        let validation = AVURLAsset(url: temporary)
        let playable = try await validation.load(.isPlayable), duration = try await validation.load(.duration)
        guard playable, duration.seconds.isFinite, duration.seconds > 0 else { throw WorkbenchError.unavailable("Playback export validation failed; originals retained") }
        // Atomic replacement, on the same volume, after successful encoder validation.
        if FileManager.default.fileExists(atPath: final.path) { _ = try FileManager.default.replaceItemAt(final, withItemAt: temporary) }
        else { try FileManager.default.moveItem(at: temporary, to: final) }
        let result = RecordingPlayback(url: final, durationSeconds: duration.seconds, mimeType: hasVideo ? "video/mp4" : "audio/mp4", markers: (manifest.markers ?? []).map { RecordingPlayback.Marker(id: $0.id, text: $0.text, seconds: Double(timeline.nanoseconds(at: $0.atNanoseconds)) / 1_000_000_000) }, fingerprint: fingerprint)
        try FileDurability.writeAtomically(JSONEncoder().encode(result), to: descriptor)
        return result
    }
}
