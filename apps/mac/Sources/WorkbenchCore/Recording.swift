import Foundation
import AVFoundation
import CoreMedia
import CoreAudio
import Darwin
import CryptoKit

public enum RecordingTrackKind: String, Codable, Sendable, CaseIterable { case screen, systemAudio = "system_audio", microphone, camera }
public enum RecordingState: String, Codable, Sendable { case prepared, recording, paused, stopped, interrupted }
public enum SegmentState: String, Codable, Sendable { case writing, sealed, corrupt, cloudConfirmed, localRemoved }

public struct RecordingTrack: Codable, Sendable {
    public let id: String
    public let kind: RecordingTrackKind
    public let sourceID: String
}
public struct RecordingSegment: Codable, Sendable {
    public let id: String
    public let sessionID: String
    public let trackID: String
    public let sequence: Int
    public let localURL: URL
    public let startNanoseconds: Int64
    public var endNanoseconds: Int64?
    public var sha256: String?
    public var size: Int64?
    public var state: SegmentState
    public let container: String
    public let codec: String
    public var cloudVersionID: String?
    // Each segment is self-contained MOV, including its own initialization tables.
    // No segment may depend on an unretained initialization fragment.
    public let initializationDependencies: [String]
}
public struct CaptureGap: Codable, Sendable {
    public let trackID: String?
    public let atNanoseconds: Int64
    public let reason: String
    public var endNanoseconds: Int64? = nil
}
public struct RecordingManifest: Codable, Sendable {
    public let schemaVersion: Int
    public let id: String
    public let ownerID: String
    public let utcAnchor: Date
    public let hostAnchorNanoseconds: Int64
    public let tracks: [RecordingTrack]
    public var state: RecordingState
    public var segments: [RecordingSegment]
    public var gaps: [CaptureGap]
    public var markers: [RecordingMarker]? = nil
    public var pauses: [RecordingPause]? = nil
}
public struct RecordingPause: Codable, Sendable {
    public let startNanoseconds: Int64
    public var endNanoseconds: Int64?
}
public struct RecordingMarker: Codable, Sendable, Identifiable {
    public let id: String
    public let text: String
    public let atNanoseconds: Int64
    public let createdAt: Date
}
struct RecordingExportManifest: Codable {
    struct Segment: Codable {
        let id: String
        let trackID: String
        let sequence: Int
        let startNanoseconds: Int64
        let endNanoseconds: Int64?
        let sha256: String?
        let size: Int64?
        let state: SegmentState
        let fileName: String?
        let container: String
        let codec: String
    }
    let schemaVersion: Int
    let sessionID: String
    let utcAnchor: Date
    let hostAnchorNanoseconds: Int64
    let state: RecordingState
    let tracks: [RecordingTrack]
    let segments: [Segment]
    let gaps: [CaptureGap]
    let markers: [RecordingMarker]
    let pauses: [RecordingPause]?
    init(manifest: RecordingManifest, names: [String: String]) {
        schemaVersion = 1
        sessionID = manifest.id; utcAnchor = manifest.utcAnchor; hostAnchorNanoseconds = manifest.hostAnchorNanoseconds
        state = manifest.state; tracks = manifest.tracks; gaps = manifest.gaps; markers = manifest.markers ?? []; pauses = manifest.pauses
        segments = manifest.segments.map {
            Segment(id: $0.id, trackID: $0.trackID, sequence: $0.sequence,
                    startNanoseconds: $0.startNanoseconds, endNanoseconds: $0.endNanoseconds,
                    sha256: $0.sha256, size: $0.size, state: $0.state, fileName: names[$0.id],
                    container: $0.container, codec: $0.codec)
        }
    }
}

public enum CaptureTime {
    public static func nanoseconds(_ time: CMTime) throws -> Int64 {
        guard time.isNumeric, time.timescale > 0 else { throw WorkbenchError.invalid("Non-numeric media time") }
        return CMTimeConvertScale(time, timescale: 1_000_000_000, method: .default).value
    }
    public static var hostNow: Int64 { (try? nanoseconds(CMClockGetTime(CMClockGetHostTimeClock()))) ?? 0 }
}

/// SQLite is authoritative. Exported manifest JSON is a recoverable projection.
/// All state is private until the server explicitly assigns an allowed audience.
public final class RecordingJournal: @unchecked Sendable {
    public let store: DurableStore
    public let directory: URL
    private let lock = NSRecursiveLock()
    public init(store: DurableStore, directory: URL) throws { self.store = store; self.directory = directory; try FileDurability.makePrivateDirectory(directory) }
    public static func isLocalOwner(_ ownerID: String) -> Bool { ownerID.hasPrefix("local:") }
    public static func localOwnerID(store: DurableStore) throws -> String {
        try store.transaction {
            if let value = try store.get(String.self, namespace: "local-capture", key: "owner") {
                guard isLocalOwner(value) else { throw WorkbenchError.invalid("Local capture owner") }
                try Identifiers.requireUUID7(String(value.dropFirst(6))); return value
            }
            let value = "local:" + Identifiers.uuid7()
            try store.put(value, namespace: "local-capture", key: "owner"); return value
        }
    }
    public func prepare(ownerID: String, sources: [RecordingTrackKind: String]) throws -> RecordingManifest {
        guard !sources.isEmpty else { throw WorkbenchError.invalid("At least one explicit recording source is required") }
        let id = Identifiers.uuid7()
        let tracks = sources.sorted(by: { $0.key.rawValue < $1.key.rawValue }).map { RecordingTrack(id: Identifiers.uuid7(), kind: $0.key, sourceID: $0.value) }
        let manifest = RecordingManifest(schemaVersion: 1, id: id, ownerID: ownerID, utcAnchor: Date(), hostAnchorNanoseconds: CaptureTime.hostNow, tracks: tracks, state: .prepared, segments: [], gaps: [])
        try save(manifest); return manifest
    }
    public func manifest(_ id: String) throws -> RecordingManifest {
        guard let value = try store.get(RecordingManifest.self, namespace: "recordings", key: id) else { throw WorkbenchError.invalid("Recording not found") }; return value
    }
    public func setState(_ id: String, state: RecordingState) throws {
        lock.lock(); defer { lock.unlock() }; var manifest = try manifest(id); manifest.state = state
        let now = CaptureTime.hostNow
        if state == .paused, manifest.pauses?.last?.endNanoseconds != nil || manifest.pauses?.isEmpty != false {
            manifest.pauses = (manifest.pauses ?? []) + [RecordingPause(startNanoseconds: manifest.segments.compactMap(\.endNanoseconds).max() ?? now, endNanoseconds: nil)]
        } else if state != .paused && state != .recording, let last = manifest.pauses?.indices.last, manifest.pauses?[last].endNanoseconds == nil {
            manifest.pauses?[last].endNanoseconds = now
        }
        if state == .recording || state == .stopped || state == .interrupted {
            for index in manifest.gaps.indices where manifest.gaps[index].endNanoseconds == nil && now > manifest.gaps[index].atNanoseconds { manifest.gaps[index].endNanoseconds = now }
        }
        try save(manifest)
    }
    /// Called on the first resumed media sample, after device startup, so a pause
    /// does not include encoder-sealing time or retain device restart latency.
    func resumeTimeline(sessionID: String, at time: Int64) throws {
        lock.lock(); defer { lock.unlock() }; var manifest = try manifest(sessionID)
        guard let last = manifest.pauses?.indices.last else { return }
        if manifest.pauses?[last].endNanoseconds == nil || time < manifest.pauses![last].endNanoseconds! {
            let end = max(time, manifest.pauses![last].startNanoseconds)
            manifest.pauses?[last].endNanoseconds = end
            try save(manifest)
        }
    }
    public func begin(sessionID: String, trackID: String, at time: Int64, codec: String) throws -> RecordingSegment {
        lock.lock(); defer { lock.unlock() }
        var manifest = try manifest(sessionID)
        guard manifest.tracks.contains(where: { $0.id == trackID }), manifest.segments.filter({ $0.trackID == trackID && $0.state == .writing }).count < 3 else { throw WorkbenchError.conflict("Track unavailable or encoder finalization backlog") }
        let sequence = (manifest.segments.filter { $0.trackID == trackID }.map(\.sequence).max() ?? -1) + 1
        let id = Identifiers.uuid7(); let trackDirectory = directory.appendingPathComponent(sessionID).appendingPathComponent(trackID)
        try FileDurability.makePrivateDirectory(trackDirectory)
        let segment = RecordingSegment(id: id, sessionID: sessionID, trackID: trackID, sequence: sequence, localURL: trackDirectory.appendingPathComponent("\(sequence)-\(id).mov"), startNanoseconds: time, endNanoseconds: nil, sha256: nil, size: nil, state: .writing, container: "mov", codec: codec, cloudVersionID: nil, initializationDependencies: [])
        manifest.segments.append(segment); try save(manifest); return segment
    }
    public func seal(_ segment: RecordingSegment, end: Int64) throws {
        guard end >= segment.startNanoseconds else { throw WorkbenchError.invalid("Media timestamps reversed") }
        let fd = open(segment.localURL.path, O_RDONLY | O_NOFOLLOW); guard fd >= 0 else { throw WorkbenchError.io("open sealed segment", errno) }
        defer { Darwin.close(fd) }
        try FileDurability.synchronize(fd)
        let hash = try FileDurability.sha256(segment.localURL)
        let size = (try FileManager.default.attributesOfItem(atPath: segment.localURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw WorkbenchError.invalid("Empty segment") }
        lock.lock(); defer { lock.unlock() }
        var manifest = try manifest(segment.sessionID)
        guard let index = manifest.segments.firstIndex(where: { $0.id == segment.id }), manifest.segments[index].state == .writing else { throw WorkbenchError.conflict("Segment state") }
        manifest.segments[index].endNanoseconds = end; manifest.segments[index].sha256 = hash; manifest.segments[index].size = size; manifest.segments[index].state = .sealed
        try store.transaction {
            try store.put(manifest, namespace: "recordings", key: manifest.id)
            if !Self.isLocalOwner(manifest.ownerID) {
                do { try store.enqueue(accountID: manifest.ownerID, kind: "recording.segment.upload", payload: JSONEncoder().encode(manifest.segments[index]), key: segment.id, replayPolicy: .idempotent) }
                catch WorkbenchError.unavailable("Queue backpressure") { /* sealed bytes/log remain authoritative; scheduled rescan enqueues later */ }
            }
        }
        try export(manifest)
    }
    public func enqueueSealed(ownerID: String) throws {
        guard !Self.isLocalOwner(ownerID) else { return }
        for manifest in try store.all(RecordingManifest.self, namespace: "recordings") where manifest.ownerID == ownerID {
            for segment in manifest.segments where segment.state == .sealed {
                do { try store.enqueue(accountID: ownerID, kind: "recording.segment.upload", payload: JSONEncoder().encode(segment), key: segment.id, replayPolicy: .idempotent) }
                catch WorkbenchError.unavailable("Queue backpressure") { return }
            }
        }
    }
    public func markCorrupt(_ segment: RecordingSegment, reason: String) throws {
        lock.lock(); defer { lock.unlock() }; var manifest = try manifest(segment.sessionID)
        guard let index = manifest.segments.firstIndex(where: { $0.id == segment.id }) else { throw WorkbenchError.invalid("Unknown segment") }
        manifest.segments[index].state = .corrupt
        manifest.gaps.append(CaptureGap(trackID: segment.trackID, atNanoseconds: CaptureTime.hostNow, reason: reason)); manifest.state = .interrupted
        try save(manifest)
    }
    public func gap(sessionID: String, trackID: String?, reason: String) throws {
        lock.lock(); defer { lock.unlock() }; var manifest = try manifest(sessionID)
        manifest.gaps.append(CaptureGap(trackID: trackID, atNanoseconds: CaptureTime.hostNow, reason: reason)); try save(manifest)
    }
    public func mark(sessionID: String, text: String) throws -> RecordingMarker {
        lock.lock(); defer { lock.unlock() }
        var manifest = try manifest(sessionID)
        guard manifest.state == .recording, (manifest.markers?.count ?? 0) < 10_000,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 2048 else { throw WorkbenchError.invalid("Active recording and bounded marker text required") }
        let marker = RecordingMarker(id: Identifiers.uuid7(), text: text, atNanoseconds: CaptureTime.hostNow, createdAt: Date())
        manifest.markers = (manifest.markers ?? []) + [marker]; try save(manifest); return marker
    }
    /// Explicit native-selected export only: verified copies, no reassignment,
    /// credentials, upload, source deletion, or claim of cloud confirmation.
    public func exportCopy(sessionID: String, ownerID: String, to destination: URL) throws -> NativeRecordingExport {
        // Immutable snapshot; slow copying must not hold the capture writer lock.
        let manifest = try manifest(sessionID)
        try Identifiers.requireUUID7(manifest.id)
        guard manifest.ownerID == ownerID else { throw WorkbenchError.permission("Recording export ownership") }
        guard [.paused, .stopped, .interrupted].contains(manifest.state),
              !manifest.segments.contains(where: { $0.state == .writing }) else { throw WorkbenchError.conflict("Pause or stop and finish sealing before export") }
        let selected = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard selected.isFileURL,
              !WorkspacePreflight.contains(directory.standardizedFileURL.resolvingSymlinksInPath().path, selected.path),
              try selected.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw WorkbenchError.invalid("Select an export directory outside recording storage") }
        let available = manifest.segments.filter { $0.state == .sealed || $0.state == .cloudConfirmed }
        guard !available.isEmpty else { throw WorkbenchError.unavailable("No sealed local recording segments to export") }
        let output = selected.appendingPathComponent("Recording-\(manifest.id)-\(Identifiers.uuid7())", isDirectory: true)
        guard mkdir(output.path, 0o700) == 0 else { throw WorkbenchError.io("create export directory", errno) }
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: output) } }
        var names: [String: String] = [:]
        for segment in available {
            try Identifiers.requireUUID7(segment.id); try Identifiers.requireUUID7(segment.trackID)
            let expected = directory.appendingPathComponent(manifest.id).appendingPathComponent(segment.trackID).appendingPathComponent("\(segment.sequence)-\(segment.id).mov").standardizedFileURL
            guard segment.localURL.standardizedFileURL == expected,
                  segment.localURL.resolvingSymlinksInPath() == expected else { throw WorkbenchError.permission("Recording segment path changed") }
            let name = "\(segment.trackID)-\(segment.sequence)-\(segment.id).mov"
            try copyVerified(segment, to: output.appendingPathComponent(name)); names[segment.id] = name
        }
        // Relative names make the exported package portable without leaking the
        // Agent's private paths. Missing/corrupt segments retain explicit states.
        let exported = RecordingExportManifest(manifest: manifest, names: names)
        try FileDurability.writeAtomically(JSONEncoder().encode(exported), to: output.appendingPathComponent("manifest.json"))
        try FileDurability.synchronizeDirectory(output); try FileDurability.synchronizeDirectory(selected)
        finished = true
        return NativeRecordingExport(sessionID: sessionID, directory: output, fileCount: available.count)
    }
    static func readExport(_ directory: URL, sourceID: String) throws -> (RecordingExportManifest, String) {
        try Identifiers.requireUUID7(sourceID)
        let file = directory.appendingPathComponent("manifest.json")
        let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true,
              (properties.fileSize ?? 0) <= 16 * 1024 * 1024 else { throw WorkbenchError.invalid("Capture export manifest") }
        let bytes = try Data(contentsOf: file), value = try JSONDecoder().decode(RecordingExportManifest.self, from: bytes)
        guard value.schemaVersion == 1, value.sessionID == sourceID,
              [.stopped, .interrupted].contains(value.state), !value.tracks.isEmpty,
              !value.segments.isEmpty, value.segments.count <= 100_000,
              value.tracks.count <= RecordingTrackKind.allCases.count,
              Set(value.tracks.map(\.id)).count == value.tracks.count,
              Set(value.segments.map(\.id)).count == value.segments.count else { throw WorkbenchError.invalid("Stop and seal this recording before choosing a project") }
        let tracks = Set(value.tracks.map(\.id))
        for track in value.tracks {
            try Identifiers.requireUUID7(track.id)
            guard value.segments.contains(where: { $0.trackID == track.id }),
                  !track.sourceID.isEmpty, track.sourceID.utf8.count <= 255 else { throw WorkbenchError.invalid("Capture track has no verifiable media interval") }
        }
        for segment in value.segments {
            try Identifiers.requireUUID7(segment.id)
            guard tracks.contains(segment.trackID), segment.sequence >= 0, segment.startNanoseconds >= 0,
                  let end = segment.endNanoseconds, end > segment.startNanoseconds,
                  segment.state != .writing else { throw WorkbenchError.invalid("Capture loss has no known duration; keep the original for recovery") }
            if let name = segment.fileName {
                guard [.sealed, .cloudConfirmed].contains(segment.state), !name.isEmpty,
                      !name.contains("/"), !name.contains("\\"), name != ".", name != "..",
                      segment.size.map({ $0 > 0 }) == true,
                      segment.sha256?.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw WorkbenchError.invalid("Capture export segment") }
            }
        }
        for gap in value.gaps {
            guard gap.trackID.map({ tracks.contains($0) }) ?? true, gap.atNanoseconds >= 0,
                  let end = gap.endNanoseconds, end > gap.atNanoseconds else { throw WorkbenchError.invalid("Capture gap duration is unknown; original remains local") }
        }
        guard value.segments.contains(where: { $0.fileName != nil }) else { throw WorkbenchError.invalid("No verified media to assign") }
        return (value, SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
    }
    /// A user-requested, distinct account copy. Its IDs and plan are durable before
    /// copying bytes or uploading; neither the original owner nor source files change.
    func importAccountCopy(from exportedDirectory: URL, sourceID: String, fingerprint: String,
                           ownerID: String, copyID: String) throws -> RecordingManifest {
        try Identifiers.requireUUID7(ownerID); try Identifiers.requireUUID7(copyID)
        let (exported, actual) = try Self.readExport(exportedDirectory, sourceID: sourceID)
        guard actual == fingerprint else { throw WorkbenchError.conflict("Capture export changed after project selection") }
        let available = exported.segments.filter { $0.fileName != nil }
        var copy: RecordingManifest
        if let saved = try store.get(RecordingManifest.self, namespace: "recordings", key: copyID) {
            guard saved.ownerID == ownerID, saved.segments.count == available.count else { throw WorkbenchError.permission("Capture copy ownership or plan changed") }
            copy = saved
            if copy.state != .prepared { return copy }
        } else {
            let trackMap = Dictionary(uniqueKeysWithValues: exported.tracks.map { ($0.id, Identifiers.uuid7()) })
            let tracks = exported.tracks.map { RecordingTrack(id: trackMap[$0.id]!, kind: $0.kind, sourceID: $0.sourceID) }
            var gaps = exported.gaps.map { CaptureGap(trackID: $0.trackID.map { trackMap[$0]! }, atNanoseconds: $0.atNanoseconds, reason: $0.reason, endNanoseconds: $0.endNanoseconds) }
            for absent in exported.segments where absent.fileName == nil {
                gaps.append(CaptureGap(trackID: trackMap[absent.trackID], atNanoseconds: absent.startNanoseconds,
                                       reason: "missing_segment_in_explicit_copy", endNanoseconds: absent.endNanoseconds))
            }
            let segments = available.map { source -> RecordingSegment in
                let id = Identifiers.uuid7(), trackID = trackMap[source.trackID]!
                let url = directory.appendingPathComponent(copyID).appendingPathComponent(trackID).appendingPathComponent("\(source.sequence)-\(id).mov")
                return RecordingSegment(id: id, sessionID: copyID, trackID: trackID, sequence: source.sequence, localURL: url,
                    startNanoseconds: source.startNanoseconds, endNanoseconds: source.endNanoseconds, sha256: source.sha256,
                    size: source.size, state: .writing, container: source.container, codec: source.codec, cloudVersionID: nil, initializationDependencies: [])
            }
            copy = RecordingManifest(schemaVersion: 1, id: copyID, ownerID: ownerID, utcAnchor: exported.utcAnchor,
                                     hostAnchorNanoseconds: exported.hostAnchorNanoseconds, tracks: tracks, state: .prepared,
                                     segments: segments, gaps: gaps, markers: exported.markers, pauses: exported.pauses)
            try save(copy)
        }
        for (index, source) in available.enumerated() {
            let segment = copy.segments[index], path = exportedDirectory.appendingPathComponent(source.fileName!).standardizedFileURL
            guard path.resolvingSymlinksInPath() == path else { throw WorkbenchError.permission("Capture export source is linked") }
            try FileDurability.makePrivateDirectory(segment.localURL.deletingLastPathComponent())
            if FileManager.default.fileExists(atPath: segment.localURL.path),
               try FileDurability.sha256(segment.localURL) == segment.sha256 { continue }
            let temporary = segment.localURL.appendingPathExtension("copying-" + Identifiers.uuid7())
            defer { try? FileManager.default.removeItem(at: temporary) }
            let input = RecordingSegment(id: source.id, sessionID: sourceID, trackID: source.trackID, sequence: source.sequence,
                localURL: path, startNanoseconds: source.startNanoseconds, endNanoseconds: source.endNanoseconds,
                sha256: source.sha256, size: source.size, state: .sealed, container: source.container,
                codec: source.codec, cloudVersionID: nil, initializationDependencies: [])
            try copyVerified(input, to: temporary)
            guard rename(temporary.path, segment.localURL.path) == 0 else { throw WorkbenchError.io("seal account capture copy", errno) }
            try FileDurability.synchronizeDirectory(segment.localURL.deletingLastPathComponent())
        }
        for index in copy.segments.indices { copy.segments[index].state = .sealed }
        copy.state = exported.state; try save(copy)
        return copy
    }
    private func copyVerified(_ segment: RecordingSegment, to destination: URL) throws {
        guard let expectedHash = segment.sha256, let expectedSize = segment.size, expectedSize > 0 else { throw WorkbenchError.invalid("Sealed segment metadata missing") }
        let source = open(segment.localURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard source >= 0 else { throw WorkbenchError.io("open recording export source", errno) }
        let input = FileHandle(fileDescriptor: source, closeOnDealloc: true); defer { try? input.close() }
        var before = stat()
        guard fstat(source, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_size == expectedSize else { throw WorkbenchError.conflict("Sealed recording changed") }
        let target = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard target >= 0 else { throw WorkbenchError.io("create recording export", errno) }
        let output = FileHandle(fileDescriptor: target, closeOnDealloc: true); defer { try? output.close() }
        var count: Int64 = 0
        var hash = SHA256()
        while let bytes = try input.read(upToCount: 1_048_576), !bytes.isEmpty {
            count += Int64(bytes.count)
            guard count <= expectedSize else { throw WorkbenchError.conflict("Sealed recording grew during export") }
            hash.update(data: bytes); try output.write(contentsOf: bytes)
        }
        var after = stat()
        let actualHash = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard fstat(source, &after) == 0, count == expectedSize, actualHash == expectedHash,
              before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw WorkbenchError.conflict("Sealed recording failed export verification") }
        try FileDurability.synchronize(target)
    }
    public func recoverInterrupted(ownerID: String? = nil) throws -> [RecordingManifest] {
        lock.lock(); defer { lock.unlock() }
        var recovered: [RecordingManifest] = []
        for var manifest in try store.all(RecordingManifest.self, namespace: "recordings") {
            if let ownerID, manifest.ownerID != ownerID { continue }
            let indexes = manifest.segments.indices.filter { manifest.segments[$0].state == .writing }
            var damaged = false
            for index in manifest.segments.indices where manifest.segments[index].state == .sealed {
                if (try? FileDurability.sha256(manifest.segments[index].localURL)) != manifest.segments[index].sha256 {
                    manifest.segments[index].state = .corrupt; damaged = true
                    manifest.gaps.append(CaptureGap(trackID: manifest.segments[index].trackID, atNanoseconds: manifest.segments[index].startNanoseconds, reason: "sealed_segment_missing_or_corrupt", endNanoseconds: manifest.segments[index].endNanoseconds))
                }
            }
            guard damaged || !indexes.isEmpty || manifest.state == .recording || manifest.state == .paused else { continue }
            for index in indexes { manifest.segments[index].state = .corrupt }
            manifest.state = .interrupted
            if let last = manifest.pauses?.indices.last, manifest.pauses?[last].endNanoseconds == nil {
                let end = manifest.pauses![last].startNanoseconds
                manifest.pauses?[last].endNanoseconds = end
            }
            manifest.gaps.append(CaptureGap(trackID: nil, atNanoseconds: CaptureTime.hostNow, reason: "process_interrupted_tail_requires_recovery"))
            try save(manifest); recovered.append(manifest)
        }
        return recovered
    }
    /// Call only after an authenticated /cloud-confirm response for this exact
    /// segment/version/hash. A presigned upload success is not a cloud confirmation.
    public func confirmCloud(sessionID: String, segmentID: String, versionID: String, sha256: String, size: Int64) throws {
        try Identifiers.requireUUID7(versionID)
        lock.lock(); defer { lock.unlock() }; var manifest = try manifest(sessionID)
        guard let index = manifest.segments.firstIndex(where: { $0.id == segmentID }), manifest.segments[index].state == .sealed,
              manifest.segments[index].sha256 == sha256, manifest.segments[index].size == size else { throw WorkbenchError.conflict("Cloud receipt does not match sealed segment") }
        manifest.segments[index].state = .cloudConfirmed; manifest.segments[index].cloudVersionID = versionID; try save(manifest)
    }
    public func removeConfirmedLocalCopy(sessionID: String, segmentID: String) throws {
        lock.lock(); defer { lock.unlock() }; var manifest = try manifest(sessionID)
        guard let index = manifest.segments.firstIndex(where: { $0.id == segmentID }), manifest.segments[index].state == .cloudConfirmed,
              manifest.segments[index].cloudVersionID != nil else { throw WorkbenchError.permission("Unique local copy cannot be deleted before cloud confirmation") }
        let url = manifest.segments[index].localURL
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url); try FileDurability.synchronizeDirectory(url.deletingLastPathComponent()) }
        manifest.segments[index].state = .localRemoved; try save(manifest)
    }
    private func save(_ manifest: RecordingManifest) throws { try store.put(manifest, namespace: "recordings", key: manifest.id); try export(manifest) }
    private func export(_ manifest: RecordingManifest) throws {
        try FileDurability.writeAtomically(JSONEncoder().encode(manifest), to: directory.appendingPathComponent(manifest.id).appendingPathComponent("manifest.json"))
    }
}

/// Serial, independent writer per track. Capture streams are never restarted for
/// normal segment rotation. Segment length is an experimental configuration, not
/// a certified bound on gaps, drift or crash loss.
public final class SegmentedTrackWriter: @unchecked Sendable {
    private let queue: DispatchQueue
    private let journal: RecordingJournal
    private let sessionID: String
    private let track: RecordingTrack
    private let interval: Int64
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var segment: RecordingSegment?
    private var lastEnd: Int64 = 0
    private var finishing = DispatchGroup()
    public var onFailure: (@Sendable (Error) -> Void)?

    public init(journal: RecordingJournal, sessionID: String, track: RecordingTrack, segmentSeconds: Int = 60) throws {
        guard (5...300).contains(segmentSeconds) else { throw WorkbenchError.invalid("Segment interval") }
        self.journal = journal; self.sessionID = sessionID; self.track = track; interval = Int64(segmentSeconds) * 1_000_000_000
        queue = DispatchQueue(label: "fde.encoder.\(track.id)")
    }
    @discardableResult public func append(_ buffer: CMSampleBuffer) throws -> Bool {
        try queue.sync {
            guard CMSampleBufferDataIsReady(buffer) else { return false }
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
            let timestamp = try CaptureTime.nanoseconds(pts)
            if let segment, timestamp < lastEnd { throw WorkbenchError.invalid("Track timestamp regressed at \(segment.sequence)") }
            if let segment, timestamp - segment.startNanoseconds >= interval { finishCurrent(through: timestamp) }
            if writer == nil { try open(sample: buffer, pts: pts, timestamp: timestamp) }
            guard let writer, let input, writer.status == .writing else { throw WorkbenchError.unavailable("Encoder not writing") }
            guard input.isReadyForMoreMediaData else {
                try journal.gap(sessionID: sessionID, trackID: track.id, reason: "encoder_backpressure")
                return false
            }
            guard input.append(buffer) else { throw writer.error ?? WorkbenchError.unavailable("Encoder rejected sample") }
            let duration = CMSampleBufferGetDuration(buffer)
            lastEnd = timestamp + max(1, (try? CaptureTime.nanoseconds(duration)) ?? ((track.kind == .screen || track.kind == .camera) ? 33_333_333 : 1))
            return true
        }
    }
    private func open(sample: CMSampleBuffer, pts: CMTime, timestamp: Int64) throws {
        let video = track.kind == .screen || track.kind == .camera
        guard let format = CMSampleBufferGetFormatDescription(sample) else { throw WorkbenchError.invalid("Sample format absent") }
        let settings: [String: Any]
        if video {
            let size = CMVideoFormatDescriptionGetDimensions(format)
            settings = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)]
        } else {
            guard let audio = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { throw WorkbenchError.invalid("Audio format absent") }
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: audio.mSampleRate, AVNumberOfChannelsKey: Int(audio.mChannelsPerFrame), AVEncoderBitRateKey: 128_000]
        }
        try journal.resumeTimeline(sessionID: sessionID, at: timestamp)
        let segment = try journal.begin(sessionID: sessionID, trackID: track.id, at: timestamp, codec: video ? "h264" : "aac")
        do {
            let writer = try AVAssetWriter(outputURL: segment.localURL, fileType: .mov)
            writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
            let input = AVAssetWriterInput(mediaType: video ? .video : .audio, outputSettings: settings, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw WorkbenchError.unavailable("Unsupported encoder combination") }
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? WorkbenchError.unavailable("Writer start") }
            writer.startSession(atSourceTime: pts)
            self.writer = writer; self.input = input; self.segment = segment; lastEnd = timestamp
        } catch { try? journal.markCorrupt(segment, reason: "encoder_open_failed"); throw error }
    }
    private func finishCurrent(through endTime: Int64? = nil) {
        guard let writer, let input, let segment else { return }
        let video = track.kind == .screen || track.kind == .camera
        let end = video ? max(lastEnd, endTime ?? lastEnd) : lastEnd
        self.writer = nil; self.input = nil; self.segment = nil
        writer.endSession(atSourceTime: CMTime(value: end, timescale: 1_000_000_000))
        input.markAsFinished(); finishing.enter()
        let group = finishing; let journal = journal; let failure = onFailure
        writer.finishWriting {
            defer { group.leave() }
            do {
                guard writer.status == .completed else { throw writer.error ?? WorkbenchError.unavailable("Encoder tail incomplete") }
                try journal.seal(segment, end: end)
            } catch { try? journal.markCorrupt(segment, reason: "encoder_tail_incomplete"); failure?(error) }
        }
    }
    public func sealTail() async {
        queue.sync { finishCurrent(through: CaptureTime.hostNow) }
        await withCheckedContinuation { continuation in finishing.notify(queue: queue) { continuation.resume() } }
    }
}
