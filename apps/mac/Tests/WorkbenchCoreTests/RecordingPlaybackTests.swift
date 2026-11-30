import Foundation
import Testing
@preconcurrency import AVFoundation
@testable import WorkbenchCore

@Suite struct RecordingPlaybackTests {
    private func fixture() throws -> (URL, RecordingJournal, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fde-playback-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileDurability.makePrivateDirectory(root)
        let store = try DurableStore(url: root.appendingPathComponent("state.sqlite"))
        return (root, try RecordingJournal(store: store, directory: root.appendingPathComponent("recordings")), try RecordingJournal.localOwnerID(store: store))
    }
    /// Generates tones and solid color frames only. Never touches a capture device/TCC.
    private func audio(_ url: URL, seconds: Double, frequency: Double) async throws {
        let caf = url.appendingPathExtension("caf")
        defer { try? FileManager.default.removeItem(at: caf) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 48_000)))
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) { buffer.floatChannelData![0][index] = Float(sin(Double(index) * frequency * 2 * .pi / 48_000) * 0.25) }
        do { let file = try AVAudioFile(forWriting: caf, settings: format.settings); try file.write(from: buffer) }
        let asset = AVURLAsset(url: caf)
        let reader = try AVAssetReader(asset: asset)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        reader.add(output)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000])
        writer.add(input); #expect(writer.startWriting()); writer.startSession(atSourceTime: .zero); #expect(reader.startReading())
        while let sample = output.copyNextSampleBuffer() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            #expect(input.append(sample))
        }
        input.markAsFinished(); await writer.finishWriting(); #expect(writer.status == .completed)
    }
    private func video(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        writer.add(input); #expect(writer.startWriting()); writer.startSession(atSourceTime: .zero)
        for index in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            var pixel: CVPixelBuffer?; #expect(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixel) == kCVReturnSuccess)
            let frame = try #require(pixel); CVPixelBufferLockBaseAddress(frame, [])
            memset(CVPixelBufferGetBaseAddress(frame), 96, CVPixelBufferGetBytesPerRow(frame) * 64)
            CVPixelBufferUnlockBaseAddress(frame, [])
            #expect(adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 30)))
        }
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1)); input.markAsFinished(); await writer.finishWriting(); #expect(writer.status == .completed)
    }
    @Test func mixedAudioRemovesPauseAndKeepsMarkersAndOriginals() async throws {
        let (root, journal, owner) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        var manifest = try journal.prepare(ownerID: owner, sources: [.microphone: "synthetic-mic", .systemAudio: "synthetic-system"])
        let origin = manifest.hostAnchorNanoseconds
        for track in manifest.tracks {
            for offset: Int64 in [0, 4_000_000_000] {
                let segment = try journal.begin(sessionID: manifest.id, trackID: track.id, at: origin + offset, codec: "aac")
                try await audio(segment.localURL, seconds: 1, frequency: track.kind == .microphone ? 440 : 660)
                try journal.seal(segment, end: origin + offset + 1_000_000_000)
            }
        }
        manifest = try journal.manifest(manifest.id); manifest.state = .stopped
        manifest.pauses = [RecordingPause(startNanoseconds: origin + 1_000_000_000, endNanoseconds: origin + 4_000_000_000)]
        manifest.markers = [RecordingMarker(id: Identifiers.uuid7(), text: "after pause", atNanoseconds: origin + 4_500_000_000, createdAt: Date())]
        try journal.store.put(manifest, namespace: "recordings", key: manifest.id)
        let playable = try await journal.playableCopy(sessionID: manifest.id, ownerID: owner)
        #expect(playable.url.pathExtension == "m4a")
        #expect(abs(playable.durationSeconds - 2) < 0.15)
        #expect(playable.markers.first?.seconds == 1.5)
        let asset = AVURLAsset(url: playable.url)
        #expect(try await asset.load(.isPlayable))
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        let output = try AVAudioFile(forReading: playable.url)
        let decoded = try #require(AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 1024)); try output.read(into: decoded)
        #expect((0..<Int(decoded.frameLength)).contains { abs(decoded.floatChannelData![0][$0]) > 0.01 })
        for segment in manifest.segments { #expect(try FileDurability.sha256(segment.localURL) == segment.sha256) }
        #expect(try journal.store.pendingCount(accountID: owner) == 0)
        #expect(try await journal.playableCopy(sessionID: manifest.id, ownerID: owner).url == playable.url)
        manifest.state = .paused
        manifest.pauses?.append(RecordingPause(startNanoseconds: origin + 5_000_000_000, endNanoseconds: nil))
        try journal.store.put(manifest, namespace: "recordings", key: manifest.id)
        #expect(try journal.recoverInterrupted(ownerID: owner).first?.state == .interrupted)
        #expect(try journal.manifest(manifest.id).pauses?.last?.endNanoseconds == origin + 5_000_000_000)
        #expect(abs(try await journal.playableCopy(sessionID: manifest.id, ownerID: owner).durationSeconds - 2) < 0.15)
    }
    @Test func screenAndAudioExportMP4AndRejectBrokenMediaWithoutDeletingOriginals() async throws {
        let (root, journal, owner) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try journal.prepare(ownerID: owner, sources: [.screen: "synthetic-screen", .microphone: "synthetic-mic"])
        for track in manifest.tracks {
            let segment = try journal.begin(sessionID: manifest.id, trackID: track.id, at: manifest.hostAnchorNanoseconds, codec: track.kind == .screen ? "h264" : "aac")
            if track.kind == .screen { try await video(segment.localURL) } else { try await audio(segment.localURL, seconds: 1, frequency: 440) }
            try journal.seal(segment, end: manifest.hostAnchorNanoseconds + (track.kind == .screen ? 1_500_000_000 : 1_000_000_000))
        }
        try journal.setState(manifest.id, state: .stopped)
        let playable = try await journal.playableCopy(sessionID: manifest.id, ownerID: owner)
        #expect(playable.url.pathExtension == "mp4")
        #expect(abs(playable.durationSeconds - 1.5) < 0.15)
        let asset = AVURLAsset(url: playable.url)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        let broken = try journal.prepare(ownerID: owner, sources: [.microphone: "synthetic-broken"])
        let segment = try journal.begin(sessionID: broken.id, trackID: broken.tracks[0].id, at: broken.hostAnchorNanoseconds, codec: "aac")
        try FileDurability.writeAtomically(Data("not media".utf8), to: segment.localURL); try journal.seal(segment, end: broken.hostAnchorNanoseconds + 1_000_000_000); try journal.setState(broken.id, state: .stopped)
        await #expect(throws: (any Error).self) { try await journal.playableCopy(sessionID: broken.id, ownerID: owner) }
        #expect(FileManager.default.fileExists(atPath: segment.localURL.path))
        #expect(!FileManager.default.fileExists(atPath: segment.localURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("playback.m4a").path))
    }
    @Test @MainActor func foregroundHostNeedsNeitherAccountNorDeveloperIDAndRejectsStaleStartBeforePermissions() async throws {
        let (root, _, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let host = try ForegroundCaptureHost(directory: root.appendingPathComponent("foreground"), mainBundleID: "test.foreground")
        #expect(try host.snapshot().status.running)
        #expect(try !host.snapshot().status.accountActive)
        await #expect(throws: (any Error).self) {
            try await host.start(NativeRecordingRequest(displayID: nil, windowID: nil, systemAudio: false, microphoneDeviceID: "synthetic", cameraDeviceID: nil, confirmedAt: Date().addingTimeInterval(-60)))
        }
        #expect(try host.snapshot().recordings.isEmpty)
        try await host.shutdown()
    }
}
