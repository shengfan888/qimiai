import Foundation
import AVFoundation
import CoreMedia
import CoreAudio

public struct TrackHealth: Sendable {
    public var lastMediaNanoseconds: Int64?
    public var lastArrivalNanoseconds: Int64?
    public var lastWriteNanoseconds: Int64?
    public var rms: Double?
    public var idleScreen: Bool
}
public struct CaptureHealthSnapshot: Sendable {
    public let tracks: [RecordingTrackKind: TrackHealth]
    public let stalledTracks: Set<RecordingTrackKind>
    public let queuedUploads: Int
    public let availableDiskBytes: Int64?
}

/// Measurements only. Host policy chooses thresholds after the required hardware
/// experiment; a static screen alone can never be labelled a dead stream.
public final class CaptureHealthMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var tracks: [RecordingTrackKind: TrackHealth] = [:]
    public init() {}
    public func reset(kinds: Set<RecordingTrackKind>) {
        lock.lock(); defer { lock.unlock() }
        tracks = Dictionary(uniqueKeysWithValues: kinds.map { ($0, TrackHealth(lastMediaNanoseconds: nil, lastArrivalNanoseconds: CaptureTime.hostNow, lastWriteNanoseconds: nil, rms: nil, idleScreen: false)) })
    }
    public func receive(_ kind: RecordingTrackKind, sample: CMSampleBuffer, written: Bool) {
        let now = CaptureTime.hostNow
        let pts = try? CaptureTime.nanoseconds(CMSampleBufferGetPresentationTimeStamp(sample))
        let level = kind == .microphone || kind == .systemAudio ? Self.audioRMS(sample) : nil
        lock.lock(); defer { lock.unlock() }
        var health = tracks[kind] ?? TrackHealth(idleScreen: false)
        health.lastMediaNanoseconds = pts; health.lastArrivalNanoseconds = now
        if written { health.lastWriteNanoseconds = now }
        health.rms = level; health.idleScreen = false; tracks[kind] = health
    }
    public func markScreenIdle() {
        lock.lock(); defer { lock.unlock() }
        var health = tracks[.screen] ?? TrackHealth(idleScreen: true)
        health.lastArrivalNanoseconds = CaptureTime.hostNow; health.idleScreen = true; tracks[.screen] = health
    }
    public func snapshot(directory: URL, queuedUploads: Int, stallThreshold: TimeInterval = 10) -> CaptureHealthSnapshot {
        lock.lock(); let current = tracks; lock.unlock()
        let now = CaptureTime.hostNow
        let stalled = Set(current.compactMap { kind, health -> RecordingTrackKind? in
            guard kind != .screen, let arrival = health.lastArrivalNanoseconds, now - arrival > Int64(stallThreshold * 1_000_000_000) else { return nil }; return kind
        })
        let available = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        return CaptureHealthSnapshot(tracks: current, stalledTracks: stalled, queuedUploads: queuedUploads, availableDiskBytes: available)
    }
    private static func audioRMS(_ sample: CMSampleBuffer) -> Double? {
        guard let format = CMSampleBufferGetFormatDescription(sample), let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mFormatID == kAudioFormatLinearPCM, description.mChannelsPerFrame > 0 else { return nil }
        let list = AudioBufferList.allocate(maximumBuffers: Int(description.mChannelsPerFrame)); defer { free(list.unsafeMutablePointer) }
        var block: CMBlockBuffer?
        let size = MemoryLayout<AudioBufferList>.size + max(0, Int(description.mChannelsPerFrame) - 1) * MemoryLayout<AudioBuffer>.size
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil, bufferListOut: list.unsafeMutablePointer, bufferListSize: size,
            blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment), blockBufferOut: &block) == noErr else { return nil }
        var sum: Double = 0; var count = 0
        for buffer in list {
            guard let bytes = buffer.mData else { continue }
            if description.mFormatFlags & kAudioFormatFlagIsFloat != 0 && description.mBitsPerChannel == 32 {
                let samples = bytes.assumingMemoryBound(to: Float.self); let length = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                for index in 0..<length { let value = Double(samples[index]); guard value.isFinite else { continue }; sum += value * value; count += 1 }
            } else if description.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 && description.mBitsPerChannel == 16 {
                let samples = bytes.assumingMemoryBound(to: Int16.self); let length = Int(buffer.mDataByteSize) / MemoryLayout<Int16>.size
                for index in 0..<length { let value = Double(samples[index]) / 32768; sum += value * value; count += 1 }
            }
        }
        return count > 0 ? sqrt(sum / Double(count)) : nil
    }
}
