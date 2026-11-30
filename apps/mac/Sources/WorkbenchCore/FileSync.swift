import Foundation
import CryptoKit
import Darwin
import CoreServices

public enum ScanExclusion: String, Codable, Sendable { case secret, dependency, git, package, symlink, cloudPlaceholder, unsupported, scope, nameCollision }
public struct ScanEntry: Sendable, Equatable { public let path: String; public let exclusion: ScanExclusion? }

public struct ScanPolicy: Codable, Sendable {
    public var selectedPrefixes: [String] = []
    public var ignoredPrefixes: [String] = []
    public var extensions: Set<String> = ["txt", "md", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "rtf", "png", "jpg", "jpeg", "gif", "heic", "tif", "tiff", "webp", "mp3", "m4a", "wav", "mp4", "mov"]
    public init() {}
    public func exclusion(relativePath: String, directory: Bool = false) -> ScanExclusion? {
        let components = relativePath.split(separator: "/").map { $0.lowercased() }
        if components.contains(".git") { return .git }
        if components.contains(where: { ["node_modules", ".venv", "venv", "pods", ".build", "build", "dist", "__pycache__", "vendor"].contains($0) }) { return .dependency }
        if components.contains(where: { $0.hasPrefix(".env") || [".ssh", ".aws", ".azure", ".gnupg", "credentials", "credentials.json", "secrets", "secrets.json", "id_rsa", "id_ed25519", ".npmrc", ".netrc", ".pypirc"].contains($0) }) { return .secret }
        if components.contains(where: { $0 == ".fde" || $0.hasPrefix(".fde-") }) { return .scope }
        if ignoredPrefixes.contains(where: { WorkspacePreflight.contains($0, relativePath) }) { return .scope }
        if !selectedPrefixes.isEmpty && !selectedPrefixes.contains(where: { WorkspacePreflight.contains($0, relativePath) || (directory && WorkspacePreflight.contains(relativePath, $0)) }) { return .scope }
        let ext = (relativePath as NSString).pathExtension.lowercased()
        if ["pem", "key", "p12", "pfx", "keychain", "keychain-db", "mobileprovision"].contains(ext) { return .secret }
        if ["app", "bundle", "framework", "photoslibrary", "pages", "numbers", "key", "sparsebundle", "vmwarevm"].contains(ext) { return .package }
        if !directory && !extensions.contains(ext) { return .unsupported }
        return nil
    }
}

public enum FileScanner {
    /// Missing/unreadable root is an error, never an empty scan or a deletion set.
    public static func scan(root: URL, policy: ScanPolicy) throws -> [ScanEntry] {
        var rootInfo = stat()
        guard lstat(root.path, &rootInfo) == 0, rootInfo.st_mode & S_IFMT == S_IFDIR else { throw WorkbenchError.unavailable("Paired root unavailable or symlinked; deletions suspended") }
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw WorkbenchError.unavailable("Paired root unavailable; deletions suspended") }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .isPackageKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        var scanError: Error?
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, error in scanError = error; return false }) else { throw WorkbenchError.unavailable("Cannot enumerate root") }
        var entries: [ScanEntry] = []; var names: [String: String] = [:]
        for case let url as URL in enumerator {
            let path = url.standardizedFileURL.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            let values = try url.resourceValues(forKeys: Set(keys))
            let directory = values.isDirectory == true
            var exclusion = policy.exclusion(relativePath: path, directory: directory)
            if values.isSymbolicLink == true { exclusion = .symlink }
            if values.isPackage == true { exclusion = .package }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw WorkbenchError.io("lstat scan", errno) }
            if (info.st_flags & UInt32(SF_DATALESS)) != 0 || (values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current) { exclusion = .cloudPlaceholder }
            if !directory && values.isRegularFile != true && exclusion == nil { exclusion = .unsupported }
            let nameKey = path.precomposedStringWithCanonicalMapping.lowercased()
            if let prior = names[nameKey], prior != path { exclusion = .nameCollision }
            names[nameKey] = path
            if directory && FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) { exclusion = .git }
            if exclusion != nil { enumerator.skipDescendants() }
            if !directory || exclusion != nil { entries.append(ScanEntry(path: path, exclusion: exclusion)) }
        }
        if let scanError { throw scanError }
        // Exclude both colliding names, including on case-sensitive volumes.
        let groups = Dictionary(grouping: entries, by: { $0.path.precomposedStringWithCanonicalMapping.lowercased() })
        return entries.map { groups[$0.path.precomposedStringWithCanonicalMapping.lowercased()]!.count > 1 ? ScanEntry(path: $0.path, exclusion: .nameCollision) : $0 }.sorted { $0.path < $1.path }
    }
}

public struct StagedFile: Codable, Sendable, Equatable {
    public let id: String
    public let relativePath: String
    public let url: URL
    public let sha256: String
    public let size: Int64
}

public enum StableStaging {
    static func openRelative(root: URL, path: String) throws -> Int32 {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\0") }) else { throw WorkbenchError.invalid("Unsafe relative path") }
        var fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw WorkbenchError.io("open root", errno) }
        for (index, part) in parts.enumerated() {
            let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | (index < parts.count - 1 ? O_DIRECTORY : 0)
            let next = openat(fd, String(part), flags)
            Darwin.close(fd)
            guard next >= 0 else { throw WorkbenchError.io("open relative path", errno) }
            fd = next
        }
        return fd
    }
    private static func same(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }
    public static func stage(root: URL, relativePath: String, stagingDirectory: URL, policy: ScanPolicy = ScanPolicy(), maximumBytes: Int64 = 4_294_967_296) throws -> StagedFile {
        guard policy.exclusion(relativePath: relativePath) == nil else { throw WorkbenchError.unavailable("Excluded from synchronization") }
        var ancestor = root
        for part in [""] + relativePath.split(separator: "/").dropLast().map(String.init) {
            if !part.isEmpty { ancestor.appendPathComponent(part) }
            let metadata = try ancestor.resourceValues(forKeys: [.isPackageKey, .isSymbolicLinkKey])
            guard metadata.isPackage != true, metadata.isSymbolicLink != true,
                  !FileManager.default.fileExists(atPath: ancestor.appendingPathComponent(".git").path) else { throw WorkbenchError.unavailable("Git, package or symlink ancestor cannot be staged") }
        }
        let source = try openRelative(root: root, path: relativePath); defer { Darwin.close(source) }
        var before = stat(); guard fstat(source, &before) == 0 else { throw WorkbenchError.io("fstat", errno) }
        guard before.st_mode & S_IFMT == S_IFREG, before.st_size <= maximumBytes, before.st_flags & UInt32(SF_DATALESS) == 0 else { throw WorkbenchError.unavailable("Not a supported materialized regular file") }
        try FileDurability.makePrivateDirectory(stagingDirectory)
        let id = Identifiers.uuid7(); let outputURL = stagingDirectory.appendingPathComponent(id + ".staged")
        let output = open(outputURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard output >= 0 else { throw WorkbenchError.io("open staging", errno) }
        var success = false
        defer { Darwin.close(output); if !success { try? FileManager.default.removeItem(at: outputURL) } }
        var hash = SHA256(); var second = SHA256(); var total: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 1_048_576)
        while true {
            let count = read(source, &buffer, buffer.count)
            if count == 0 { break }; if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw WorkbenchError.io("read source", errno) }
            total += Int64(count); guard total <= maximumBytes else { throw WorkbenchError.unavailable("File exceeded staging limit") }
            let data = Data(buffer.prefix(count)); hash.update(data: data)
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < count {
                    let n = write(output, bytes.baseAddress!.advanced(by: offset), count - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw WorkbenchError.io("write staging", errno) }; offset += n
                }
            }
        }
        guard lseek(source, 0, SEEK_SET) == 0 else { throw WorkbenchError.io("seek source", errno) }
        while true {
            let count = read(source, &buffer, buffer.count)
            if count == 0 { break }; if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw WorkbenchError.io("verify source", errno) }; second.update(data: Data(buffer.prefix(count)))
        }
        var after = stat(); guard fstat(source, &after) == 0 else { throw WorkbenchError.io("fstat after", errno) }
        let current = try openRelative(root: root, path: relativePath); defer { Darwin.close(current) }
        var pathNow = stat(); guard fstat(current, &pathNow) == 0 else { throw WorkbenchError.io("fstat current path", errno) }
        let digest = hash.finalize(); let checked = second.finalize()
        guard same(before, after), same(after, pathNow), total == before.st_size, digest == checked else { throw WorkbenchError.conflict("File changed while staging; rescan required") }
        try FileDurability.synchronize(output); try FileDurability.synchronizeDirectory(stagingDirectory)
        success = true
        return StagedFile(id: id, relativePath: relativePath, url: outputURL, sha256: digest.map { String(format: "%02x", $0) }.joined(), size: total)
    }
}

public struct SyncBaseline: Codable, Sendable {
    public enum State: String, Codable, Sendable { case current, rebuildRequired }
    public var cursor: String
    public var expiresAt: Date
    public var state: State
    public var hashes: [String: String]
    public var tombstones: Set<String>
    public init(cursor: String, expiresAt: Date, hashes: [String: String], tombstones: Set<String> = []) {
        self.cursor = cursor; self.expiresAt = expiresAt; self.state = .current; self.hashes = hashes; self.tombstones = tombstones
    }
    public mutating func requireFresh(now: Date = Date()) throws {
        guard state == .current, expiresAt > now else { state = .rebuildRequired; throw WorkbenchError.conflict("Expired baseline; uploads/deletes blocked pending baseline and conflict rebuild") }
    }
    public func mayUpload(_ path: String, now: Date = Date()) -> Bool { state == .current && expiresAt > now && !tombstones.contains(path) }
}

public struct DownloadResult: Sendable {
    public let installed: Bool
    public let localURL: URL
    public let preservedOriginal: URL?
}

public enum ProtectedDownloads {
    private static func requireRegular(_ url: URL) throws {
        var value = stat()
        guard lstat(url.path, &value) == 0, value.st_mode & S_IFMT == S_IFREG else { throw WorkbenchError.unavailable("Download operations require ordinary files, never symlinks/packages") }
        guard url.deletingLastPathComponent().standardizedFileURL.path == url.deletingLastPathComponent().resolvingSymlinksInPath().path else { throw WorkbenchError.unavailable("Download parent must be a canonical directory") }
    }
    /// Incoming must already be a verified ordinary file on the destination volume.
    /// Existing inode is atomically exchanged into the preserved directory so a
    /// writer retaining its old descriptor cannot overwrite the downloaded inode.
    public static func install(incoming: URL, destination: URL, expectedSHA256: String, baselineSHA256: String?, preservedDirectory: URL, preservationID: String? = nil) throws -> DownloadResult {
        if let preservationID { try Identifiers.requireUUID7(preservationID) }
        try FileDurability.makePrivateDirectory(preservedDirectory)
        let preserved = preservedDirectory.appendingPathComponent((preservationID ?? Identifiers.uuid7()) + "-" + destination.lastPathComponent)
        let exists = FileManager.default.fileExists(atPath: destination.path)
        let prepared = FileManager.default.fileExists(atPath: preserved.path)
        if preservationID != nil, exists {
            try requireRegular(destination)
            if try FileDurability.sha256(destination) == expectedSHA256 { return DownloadResult(installed: true, localURL: destination, preservedOriginal: prepared ? preserved : nil) }
        }
        if prepared {
            try requireRegular(preserved)
            guard preservationID != nil, try FileDurability.sha256(preserved) == expectedSHA256 else { throw WorkbenchError.conflict("Recovery slot requires review") }
        } else {
            try requireRegular(incoming)
            guard try FileDurability.sha256(incoming) == expectedSHA256 else { throw WorkbenchError.conflict("Downloaded hash mismatch") }
        }
        if exists {
            try requireRegular(destination)
            let current = try FileDurability.sha256(destination)
            if baselineSHA256 == nil || current != baselineSHA256 {
                if !prepared { guard renamex_np(incoming.path, preserved.path, UInt32(RENAME_EXCL)) == 0 else { throw WorkbenchError.io("preserve remote conflict", errno) } }
                try FileDurability.synchronizeDirectory(preservedDirectory)
                return DownloadResult(installed: false, localURL: preserved, preservedOriginal: destination)
            }
            // First place the incoming content in its final recovery slot. Atomic
            // exchange puts the original entity directly into that durable slot.
            if !prepared { guard renamex_np(incoming.path, preserved.path, UInt32(RENAME_EXCL)) == 0 else { throw WorkbenchError.io("prepare exchange", errno) } }
            try FileDurability.synchronizeDirectory(preservedDirectory)
            guard renamex_np(preserved.path, destination.path, UInt32(RENAME_SWAP)) == 0 else { throw WorkbenchError.io("exchange; incoming retained in preservation directory", errno) }
            try FileDurability.synchronizeDirectory(destination.deletingLastPathComponent())
            try FileDurability.synchronizeDirectory(preservedDirectory)
            return DownloadResult(installed: true, localURL: destination, preservedOriginal: preserved)
        }
        guard renamex_np((prepared ? preserved : incoming).path, destination.path, UInt32(RENAME_EXCL)) == 0 else { throw WorkbenchError.io("install new file; concurrent creation preserved", errno) }
        try FileDurability.synchronizeDirectory(destination.deletingLastPathComponent())
        return DownloadResult(installed: true, localURL: destination, preservedOriginal: nil)
    }
    public static func applyTombstone(destination: URL, baselineSHA256: String, preservedDirectory: URL, baseline: inout SyncBaseline, path: String, preservationID: String? = nil) throws -> URL? {
        try baseline.requireFresh()
        if let preservationID { try Identifiers.requireUUID7(preservationID) }
        let preserved = preservedDirectory.appendingPathComponent((preservationID ?? Identifiers.uuid7()) + "-" + destination.lastPathComponent)
        guard FileManager.default.fileExists(atPath: destination.deletingLastPathComponent().path) else { throw WorkbenchError.unavailable("Root unavailable; tombstone deferred") }
        baseline.tombstones.insert(path)
        guard FileManager.default.fileExists(atPath: destination.path) else { return FileManager.default.fileExists(atPath: preserved.path) ? preserved : nil }
        try requireRegular(destination)
        guard try FileDurability.sha256(destination) == baselineSHA256 else { throw WorkbenchError.conflict("Delete/edit conflict; local entity retained") }
        try FileDurability.makePrivateDirectory(preservedDirectory)
        guard renamex_np(destination.path, preserved.path, UInt32(RENAME_EXCL)) == 0 else { throw WorkbenchError.io("preserve deleted entity", errno) }
        try FileDurability.synchronizeDirectory(preservedDirectory)
        try FileDurability.synchronizeDirectory(destination.deletingLastPathComponent())
        return preserved
    }
}

public enum ScanHint: Sendable, Equatable { case startup, periodic, changed, fullRescan, rootUnavailable }

/// FSEvents only invalidates scan state. It never directly generates remote deletes.
private final class ScanHintCallback {
    let callback: @Sendable (ScanHint) -> Void
    init(_ callback: @escaping @Sendable (ScanHint) -> Void) { self.callback = callback }
}
public final class FileEventMonitor {
    private var stream: FSEventStreamRef?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "fde.filesystem.hints")
    private let callback: @Sendable (ScanHint) -> Void
    public init(callback: @escaping @Sendable (ScanHint) -> Void) { self.callback = callback }
    public func start(root: URL, interval: TimeInterval = 300) throws {
        guard interval > 0 else { throw WorkbenchError.invalid("Rescan interval") }
        stop()
        let box = ScanHintCallback(callback)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(), retain: { pointer in
            guard let pointer else { return nil }; _ = Unmanaged<ScanHintCallback>.fromOpaque(pointer).retain(); return pointer
        }, release: { pointer in if let pointer { Unmanaged<ScanHintCallback>.fromOpaque(pointer).release() } }, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, count, _, flags, _ in
            guard let info else { return }
            let monitor = Unmanaged<ScanHintCallback>.fromOpaque(info).takeUnretainedValue()
            var hint: ScanHint = .changed
            for index in 0..<count {
                let value = flags[index]
                if value & UInt32(kFSEventStreamEventFlagRootChanged) != 0 { hint = .rootUnavailable; break }
                if value & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped) != 0 { hint = .fullRescan }
            }
            monitor.callback(hint)
        }, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1, UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        guard let stream else { throw WorkbenchError.unavailable("FSEvents stream") }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else { stop(); throw WorkbenchError.unavailable("FSEvents start") }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.callback(.periodic) }; timer.resume(); self.timer = timer
        callback(.startup)
    }
    public func stop() {
        timer?.cancel(); timer = nil
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }; stream = nil
    }
    deinit { stop() }
}
