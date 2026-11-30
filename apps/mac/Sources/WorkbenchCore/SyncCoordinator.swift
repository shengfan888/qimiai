import Foundation
import CryptoKit
import Darwin

public enum SyncMode: String, Codable, Sendable { case uploadOnly, bidirectional }
public struct SyncPairing: Codable, Sendable {
    public let id: String
    public let accountID: String
    public let deviceID: String
    public let projectID: String
    public let directory: URL
    public let managedDirectory: URL
    public var bookmark: WorkspaceBookmark?
    public var managedBookmark: WorkspaceBookmark?
    public var policy: ScanPolicy
    public var mode: SyncMode
    public let rootDevice: UInt64
    public let rootInode: UInt64
    public init(accountID: String, deviceID: String, projectID: String, directory: URL, managedDirectory: URL, bookmark: WorkspaceBookmark? = nil, policy: ScanPolicy = ScanPolicy(), mode: SyncMode = .uploadOnly, managedBookmark: WorkspaceBookmark? = nil) throws {
        try Identifiers.requireUUID7(deviceID); try Identifiers.requireUUID7(projectID)
        let directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        let managed = managedDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard !WorkspacePreflight.contains(directory.path, managed.path), !WorkspacePreflight.contains(managed.path, directory.path) else { throw WorkbenchError.invalid("Managed storage must be separate from paired materials") }
        if let bookmark { guard bookmark.accountID == accountID, bookmark.projectID == projectID else { throw WorkbenchError.permission("Bookmark ownership") } }
        if let managedBookmark { guard managedBookmark.accountID == accountID, managedBookmark.projectID == projectID else { throw WorkbenchError.permission("Recovery bookmark ownership") } }
        var info = stat(); guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw WorkbenchError.unavailable("Pairing directory unavailable") }
        id = Identifiers.uuid7(); self.accountID = accountID; self.deviceID = deviceID; self.projectID = projectID
        self.directory = directory; self.managedDirectory = managed; self.bookmark = bookmark; self.managedBookmark = managedBookmark; self.policy = policy; self.mode = mode
        rootDevice = UInt64(info.st_dev); rootInode = UInt64(info.st_ino)
    }
}
public struct SyncedAsset: Codable, Sendable {
    public let id: String
    public let path: String
    public let versionID: String
    public let revision: Int
    public let sha256: String
}
public struct SyncConflict: Codable, Sendable {
    public let id: String
    public let path: String
    public let reason: String
    public let preservedURL: URL?
    public let createdAt: Date
}
private struct BaselineDownload: Codable {
    var requestKey = Identifiers.uuid7()
    var snapshotID: String?
    var token: String?
    var cursor: Int64 = 0
    var rootRevision: Int = 0
    var expiresAt: String?
    var items: [JSONValue] = []
    var next: String?
    var acknowledgeKey = Identifiers.uuid7()
}
public struct SyncStatus: Codable, Sendable {
    public let pairingID: String
    public let phase: String
    public let cursor: Int64
    public let pendingUploads: Int
    public let conflicts: [SyncConflict]
}
private struct PairingState: Codable {
    var pairing: SyncPairing
    var registrationKey = Identifiers.uuid7()
    var rootID: String?
    var rootRevision = 0
    var phase = "baseline_required"
    var rebuildingExpired = false
    var baseline: BaselineDownload?
    var token: String?
    var cursor: Int64 = 0
    var lastContact = Date.distantPast
    var assets: [String: SyncedAsset] = [:]
    var tombstones: Set<String> = []
    var conflicts: [SyncConflict] = []
    var pending: [String: String] = [:]
    var cursorAckKey: String?
    var cursorToAcknowledge: Int64?
}
struct SyncUploadJob: Codable, Sendable {
    let pairingID: String
    let file: StagedFile
    let destination: UploadDestination
}
private struct DownloadOperation: Codable {
    let id: String
    let asset: SyncedAsset
    let baselineHash: String?
    var incoming: URL?
}
private struct SyncMutation: Codable {
    let id: String
    let pairingID: String
    let assetID: String
    let revision: Int
    let method: String
    let suffix: [String]
    let body: JSONValue?
}

/// One actor owns pairing state. Hints only schedule a scan; they never imply deletion.
public actor SyncCoordinator {
    private let client: BackendClient
    private let store: DurableStore
    private let upload: UploadPipeline
    private var scopes: [String: SecurityScopedDirectory] = [:]
    private var monitors: [String: FileEventMonitor] = [:]
    private var hints: Set<String> = []
    private var cycling = false
    private var namespace: String { "sync:\(client.accountID):\(client.deviceID)" }
    public init(client: BackendClient, store: DurableStore, upload: UploadPipeline) { self.client = client; self.store = store; self.upload = upload }
    public func pair(_ pairing: SyncPairing) throws {
        guard pairing.accountID == client.accountID, pairing.deviceID == client.deviceID else { throw WorkbenchError.permission("Pairing belongs to another account/device") }
        let existing = try states()
        try WorkspacePreflight.inspect(pairing.directory, pairedRoots: existing.map { $0.pairing.directory })
        try FileDurability.makePrivateDirectory(pairing.managedDirectory)
        var info = stat(); guard lstat(pairing.managedDirectory.path, &info) == 0, UInt64(info.st_dev) == pairing.rootDevice else { throw WorkbenchError.unavailable("Recovery storage must be on the paired directory's volume") }
        try save(PairingState(pairing: pairing)); try watch(pairing)
    }
    public func restore() throws { for state in try states() { do { try watch(state.pairing) } catch { hints.insert(state.pairing.id) } } }
    public func contains(directory: URL, projectID: String) throws -> Bool {
        if let existing = try states().first(where: { $0.pairing.directory == directory.standardizedFileURL.resolvingSymlinksInPath() }) {
            guard existing.pairing.projectID == projectID else { throw WorkbenchError.conflict("Directory is already paired to another project") }; return true
        }
        return false
    }
    public func stop() { for monitor in monitors.values { monitor.stop() }; monitors = [:]; scopes = [:] }
    private func watch(_ pairing: SyncPairing) throws {
        if let bookmark = pairing.bookmark { let scope = try bookmark.resolve(); guard scope.url.standardizedFileURL.resolvingSymlinksInPath() == pairing.directory else { throw WorkbenchError.permission("Bookmark target changed") }; scopes[pairing.id] = scope }
        if let bookmark = pairing.managedBookmark { let scope = try bookmark.resolve(); guard scope.url.standardizedFileURL.resolvingSymlinksInPath() == pairing.managedDirectory else { throw WorkbenchError.permission("Recovery bookmark target changed") }; scopes[pairing.id + ":recovery"] = scope }
        try validateRoot(pairing)
        let monitor = FileEventMonitor { [weak self] _ in Task { await self?.hint(pairing.id) } }
        try monitor.start(root: pairing.directory); monitors[pairing.id] = monitor; hints.insert(pairing.id)
    }
    private func hint(_ id: String) { hints.insert(id) }
    public func status() throws -> [SyncStatus] { try states().map { SyncStatus(pairingID: $0.pairing.id, phase: $0.phase, cursor: $0.cursor, pendingUploads: $0.pending.count, conflicts: $0.conflicts) } }
    /// All persisted records for this account, including prior device namespaces.
    /// This is a record count, not an inference that a conflict has been resolved.
    public func persistentConflictCount() throws -> Int64 {
        try store.transaction {
            var count: Int64 = 0
            for namespace in try store.documentNamespaces(prefix: "sync:\(client.accountID):") where namespace.split(separator: ":").count == 3 {
                for state in try store.all(PairingState.self, namespace: namespace) where state.pairing.accountID == client.accountID {
                    let next = count.addingReportingOverflow(Int64(state.conflicts.count))
                    guard !next.overflow else { throw WorkbenchError.invalid("Conflict count overflow") }
                    count = next.partialValue
                }
            }
            return count
        }
    }
    public func pairings() throws -> [SyncPairing] { try states().map(\.pairing) }
    public func renewBookmark(pairingID: String, bookmark: WorkspaceBookmark, managedBookmark: WorkspaceBookmark? = nil) throws {
        var current = try state(pairingID)
        guard bookmark.accountID == client.accountID, bookmark.projectID == current.pairing.projectID else { throw WorkbenchError.permission("Bookmark ownership") }
        let scope = try bookmark.resolve()
        guard scope.url.standardizedFileURL.resolvingSymlinksInPath() == current.pairing.directory else { throw WorkbenchError.conflict("请重新选择原配对目录；不能用新目录替换已有基线。") }
        try validateRoot(current.pairing)
        current.pairing.bookmark = bookmark
        if let managedBookmark {
            guard managedBookmark.accountID == client.accountID, managedBookmark.projectID == current.pairing.projectID else { throw WorkbenchError.permission("Recovery bookmark ownership") }
            let recovery = try managedBookmark.resolve()
            guard recovery.url.standardizedFileURL.resolvingSymlinksInPath() == current.pairing.managedDirectory else { throw WorkbenchError.conflict("请重新选择原保全目录；已有保全副本不会移动。") }
            current.pairing.managedBookmark = managedBookmark
        }
        try save(current); try watch(current.pairing)
    }
    private func states() throws -> [PairingState] { try store.all(PairingState.self, namespace: namespace) }
    private func state(_ id: String) throws -> PairingState { guard let value = try store.get(PairingState.self, namespace: namespace, key: id) else { throw WorkbenchError.invalid("Unknown pairing") }; return value }
    private func save(_ value: PairingState) throws { try store.put(value, namespace: namespace, key: value.pairing.id) }
    private func validateRoot(_ pairing: SyncPairing) throws {
        guard try store.accountIsActive(client.accountID) else { throw WorkbenchError.permission("Account suspended") }
        var info = stat()
        guard lstat(pairing.directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, UInt64(info.st_dev) == pairing.rootDevice, UInt64(info.st_ino) == pairing.rootInode,
              pairing.directory.resolvingSymlinksInPath() == pairing.directory else { throw WorkbenchError.unavailable("Root missing/replaced; synchronization suspended") }
    }
    static func checkedPath(_ path: String, root: URL, createParents: Bool = false, allowMissingParents: Bool = false) throws -> URL {
        let pieces = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !pieces.isEmpty, !path.contains("\\"), !path.unicodeScalars.contains(where: { $0.value < 32 }), pieces.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw WorkbenchError.invalid("Unsafe sync path") }
        var parent = root
        for piece in pieces.dropLast() {
            parent.appendPathComponent(String(piece))
            if createParents && !FileManager.default.fileExists(atPath: parent.path) { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false) }
            var info = stat()
            if lstat(parent.path, &info) != 0 { if allowMissingParents && errno == ENOENT { continue }; throw WorkbenchError.unavailable("Sync parent unavailable") }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw WorkbenchError.unavailable("Sync parent linked or not a directory") }
        }
        return parent.appendingPathComponent(String(pieces.last!))
    }
    public func cycle(forceScan: Bool = false) async throws {
        guard !cycling else { return }; cycling = true; defer { cycling = false }
        for saved in try states() {
            try Task.checkCancellation()
            var current = saved
            do {
                try validateRoot(current.pairing)
                if current.rootID == nil {
                    let fingerprint = SHA256.hash(data: Data(current.pairing.directory.path.utf8)).map { String(format: "%02x", $0) }.joined()
                    let root = try await client.registerSyncRoot(projectID: current.pairing.projectID, fingerprint: fingerprint, writerID: current.pairing.id, exclusions: current.pairing.policy.ignoredPrefixes, key: current.registrationKey)
                    current.rootID = try root.requiredString("id"); current.rootRevision = Int(try root.requiredInteger("revision")); try save(current)
                }
                if current.phase == "ready" && Date().timeIntervalSince(current.lastContact) > 89 * 86400 { current.phase = "baseline_required"; current.rebuildingExpired = true; current.baseline = nil; try save(current) }
                if current.phase != "ready" { try await rebuild(&current) }
                try await pull(&current)
                if forceScan || hints.remove(current.pairing.id) != nil { try scan(&current) }
            } catch {
                if case WorkbenchError.http(410, _) = error { current.phase = "baseline_required"; current.rebuildingExpired = true; current.baseline = nil; try save(current) }
                if case WorkbenchError.http(409, let code) = error, ["baseline_mismatch", "sync_baseline_required"].contains(code) { current.phase = "baseline_required"; current.rebuildingExpired = true; current.baseline = nil; try save(current) }
                throw error
            }
        }
    }
    private func rebuild(_ current: inout PairingState) async throws {
        guard let rootID = current.rootID else { throw WorkbenchError.invalid("Sync root") }
        if current.baseline == nil {
            let root = try await client.request(JSONValue.self, path: ["sync", "roots", rootID]).value
            current.rootRevision = Int(try root.requiredInteger("revision")); current.baseline = BaselineDownload(); try save(current)
        }
        if current.baseline!.snapshotID == nil {
            let page = try await client.requestBaseline(rootID: rootID, revision: current.rootRevision, key: current.baseline!.requestKey)
            current.baseline!.snapshotID = try page.requiredString("snapshot_id"); current.baseline!.token = try page.requiredString("baseline_token")
            current.baseline!.cursor = try page.requiredInteger("cursor"); current.baseline!.rootRevision = Int(try page.requiredInteger("root_revision"))
            current.baseline!.expiresAt = page.object?["expires_at"]?.string; current.baseline!.items = page.object?["items"]?.array ?? []
            current.baseline!.next = page.object?["next_cursor"]?.string; try save(current)
        }
        while let after = current.baseline!.next {
            let page = try await client.request(JSONValue.self, path: ["sync", "roots", rootID, "baselines", current.baseline!.snapshotID!], query: [URLQueryItem(name: "after", value: after)]).value
            let next = page.object?["next_cursor"]?.string
            guard next != after else { throw WorkbenchError.invalid("Baseline cursor did not advance") }
            current.baseline!.items += page.object?["items"]?.array ?? []; current.baseline!.next = next; try save(current)
        }
        let snapshot = current.baseline!
        let paths = Set(try snapshot.items.map { try $0.requiredString("path") })
        for item in snapshot.items { try await applyAsset(item, current: &current) }
        if current.rebuildingExpired {
            for entry in try FileScanner.scan(root: current.pairing.directory, policy: current.pairing.policy) where entry.exclusion == nil && !paths.contains(entry.path) {
                current.tombstones.insert(entry.path); conflict(&current, path: entry.path, reason: "offline_baseline_orphan_requires_explicit_recovery")
            }
            for path in current.assets.keys where !paths.contains(path) { current.tombstones.insert(path); conflict(&current, path: path, reason: "absent_from_rebuilt_baseline") }
        }
        try save(current) // Conflicts and preserved originals precede server acknowledgement.
        let ack = try await client.request(JSONValue.self, method: "POST", path: ["sync", "roots", rootID, "acknowledge"], body: .object(["snapshot_id": .string(snapshot.snapshotID!), "baseline_token": .string(snapshot.token!)]), idempotencyKey: snapshot.acknowledgeKey, ifMatch: String(snapshot.rootRevision)).value
        current.rootRevision = Int(try ack.requiredInteger("revision")); current.token = snapshot.token; current.cursor = snapshot.cursor
        current.phase = "ready"; current.baseline = nil; current.rebuildingExpired = false; current.lastContact = Date(); try save(current)
    }
    private func acknowledgeCursor(_ current: inout PairingState) async throws {
        guard let cursor = current.cursorToAcknowledge, let key = current.cursorAckKey, let root = current.rootID, let token = current.token else { return }
        let ack = try await client.acknowledgeSyncCursor(rootID: root, baselineToken: token, cursor: cursor, revision: current.rootRevision, key: key)
        current.rootRevision = Int(try ack.requiredInteger("revision")); current.cursor = cursor; current.cursorAckKey = nil; current.cursorToAcknowledge = nil; current.lastContact = Date(); try save(current)
    }
    private func pull(_ current: inout PairingState) async throws {
        try await acknowledgeCursor(&current)
        while true {
            let page = try await client.syncChanges(projectID: current.pairing.projectID, cursor: current.cursor)
            for change in page.object?["items"]?.array ?? [] {
                if change.object?["kind"]?.string == "deleted" { try applyDeletion(change, current: &current) }
                else if let asset = change.object?["payload"] { try await applyAsset(asset, current: &current) }
            }
            let cursor = try page.requiredInteger("cursor")
            guard cursor >= current.cursor else { throw WorkbenchError.invalid("Sync cursor regressed") }
            if cursor != current.cursor { current.cursorToAcknowledge = cursor; current.cursorAckKey = Identifiers.uuid7(); try save(current); try await acknowledgeCursor(&current) }
            current.lastContact = Date(); try save(current)
            if page.object?["next_cursor"]?.integer == nil { return }
        }
    }
    private func metadata(assetID: String, versionID: String) async throws -> JSONValue {
        var after: String?
        repeat {
            let page = try await client.request(JSONValue.self, path: ["assets", assetID, "versions"], query: after.map { [URLQueryItem(name: "after", value: $0)] } ?? []).value
            if let value = page.object?["items"]?.array?.first(where: { $0.object?["id"]?.string == versionID }) { return value }
            let next = page.object?["next_cursor"]?.string
            guard next == nil || next != after else { throw WorkbenchError.invalid("Version cursor did not advance") }; after = next
        } while after != nil
        throw WorkbenchError.conflict("Snapshot version no longer available")
    }
    private func applyAsset(_ value: JSONValue, current: inout PairingState) async throws {
        let id = try value.requiredString("id"), path = try value.requiredString("path"), version = try value.requiredString("current_version_id")
        guard current.pairing.policy.exclusion(relativePath: path) == nil else { return }
        let destination = try Self.checkedPath(path, root: current.pairing.directory, createParents: current.pairing.mode == .bidirectional, allowMissingParents: current.pairing.mode == .uploadOnly)
        let old = current.assets[path]
        if old?.versionID == version { return }
        let info = try await metadata(assetID: id, versionID: version)
        let asset = SyncedAsset(id: id, path: path, versionID: version, revision: Int(try value.requiredInteger("revision")), sha256: try info.requiredString("sha256"))
        if let renamed = current.assets.values.first(where: { $0.id == id && $0.path != path }) {
            // Download the registered new path first; retain the old entity and expose
            // the rename for explicit reconciliation instead of guessing by inode.
            current.tombstones.insert(renamed.path); conflict(&current, path: renamed.path, reason: "remote_rename_old_entity_retained")
        }
        if current.pairing.mode == .uploadOnly {
            if FileManager.default.fileExists(atPath: destination.path), (try? FileDurability.sha256(destination)) != asset.sha256 { conflict(&current, path: path, reason: "remote_change_requires_download_or_review") }
            current.assets[path] = asset; try save(current); return
        }
        let operationKey = current.pairing.id + ":" + id + ":" + version + ":" + path
        var operation = try store.get(DownloadOperation.self, namespace: namespace + ":downloads", key: operationKey) ?? DownloadOperation(id: Identifiers.uuid7(), asset: asset, baselineHash: old?.sha256)
        try store.put(operation, namespace: namespace + ":downloads", key: operationKey)
        let preserved = current.pairing.managedDirectory.appendingPathComponent("preserved")
        let slot = preserved.appendingPathComponent(operation.id + "-" + destination.lastPathComponent)
        if operation.incoming == nil || (!FileManager.default.fileExists(atPath: operation.incoming!.path) && !FileManager.default.fileExists(atPath: slot.path)) {
            operation.incoming = try await client.downloadVersion(id: version, expectedSHA256: asset.sha256, into: current.pairing.managedDirectory.appendingPathComponent("downloads"))
            try store.put(operation, namespace: namespace + ":downloads", key: operationKey)
        }
        try validateRoot(current.pairing)
        do {
            let result = try ProtectedDownloads.install(incoming: operation.incoming!, destination: destination, expectedSHA256: asset.sha256, baselineSHA256: operation.baselineHash, preservedDirectory: preserved, preservationID: operation.id)
            if !result.installed { conflict(&current, path: path, reason: "concurrent_local_remote_edit", preserved: result.localURL) }
            else if let original = result.preservedOriginal { conflict(&current, path: path, reason: "original_entity_preserved", preserved: original, informational: true) }
        } catch WorkbenchError.conflict("Recovery slot requires review") {
            // The swap can have committed before our asset checkpoint. A later
            // save may then change the destination. The slot is the old entity,
            // not necessarily incoming bytes: never overwrite or reject it forever.
            if operation.incoming == nil || (try? FileDurability.sha256(operation.incoming!)) != asset.sha256 {
                operation.incoming = try await client.downloadVersion(id: version, expectedSHA256: asset.sha256, into: current.pairing.managedDirectory.appendingPathComponent("downloads"))
                try store.put(operation, namespace: namespace + ":downloads", key: operationKey)
            }
            try validateRoot(current.pairing)
            conflict(&current, path: path, reason: "ambiguous_swap_original_preserved", preserved: slot)
            conflict(&current, path: path, reason: "ambiguous_swap_remote_preserved", preserved: operation.incoming)
            // Current local bytes remain in place. Both recovery links and the
            // remote version are persisted together before a cursor is acknowledged.
        }
        current.assets[path] = asset; current.tombstones.remove(path); try save(current)
    }
    private func applyDeletion(_ change: JSONValue, current: inout PairingState) throws {
        guard let payload = change.object?["payload"] else { throw WorkbenchError.invalid("Deletion payload") }
        let path = try payload.requiredString("path")
        guard current.pairing.policy.exclusion(relativePath: path) == nil else { return }
        try validateRoot(current.pairing); current.tombstones.insert(path); try save(current)
        let destination = try Self.checkedPath(path, root: current.pairing.directory, allowMissingParents: true)
        guard current.pairing.mode == .bidirectional, let old = current.assets[path] else { conflict(&current, path: path, reason: "remote_deleted_local_retained"); try save(current); return }
        let operationKey = current.pairing.id + ":" + path + ":" + String(try change.requiredInteger("position"))
        let preservationID = try store.get(String.self, namespace: namespace + ":deletions", key: operationKey) ?? Identifiers.uuid7()
        try store.put(preservationID, namespace: namespace + ":deletions", key: operationKey)
        var baseline = SyncBaseline(cursor: String(current.cursor), expiresAt: Date().addingTimeInterval(60), hashes: [path: old.sha256])
        do {
            let preserved = try ProtectedDownloads.applyTombstone(destination: destination, baselineSHA256: old.sha256, preservedDirectory: current.pairing.managedDirectory.appendingPathComponent("preserved"), baseline: &baseline, path: path, preservationID: preservationID)
            conflict(&current, path: path, reason: "remote_deleted_original_preserved", preserved: preserved)
        } catch WorkbenchError.conflict { conflict(&current, path: path, reason: "delete_edit_conflict") }
        try save(current)
    }
    private func conflict(_ current: inout PairingState, path: String, reason: String, preserved: URL? = nil, informational: Bool = false) {
        guard !current.conflicts.contains(where: { $0.path == path && $0.reason == reason && $0.preservedURL == preserved }) else { return }
        current.conflicts.append(SyncConflict(id: Identifiers.uuid7(), path: path, reason: reason, preservedURL: preserved, createdAt: Date()))
    }
    private func scan(_ current: inout PairingState) throws {
        try validateRoot(current.pairing)
        let entries = try FileScanner.scan(root: current.pairing.directory, policy: current.pairing.policy)
        for entry in entries where entry.exclusion == nil {
            guard current.pending[entry.path] == nil, !current.tombstones.contains(entry.path), !current.conflicts.contains(where: { $0.path == entry.path && $0.reason != "original_entity_preserved" }) else { continue }
            let file = try StableStaging.stage(root: current.pairing.directory, relativePath: entry.path, stagingDirectory: current.pairing.managedDirectory.appendingPathComponent("staging"), policy: current.pairing.policy)
            if file.sha256 == current.assets[entry.path]?.sha256 { try FileManager.default.removeItem(at: file.url); continue }
            let old = current.assets[entry.path]
            let destination = try UploadDestination(projectID: current.pairing.projectID, assetID: old?.id, baseVersionID: old?.versionID, assetRevision: old?.revision, audience: "internal", syncRootID: current.rootID, baselineToken: current.token, syncCursor: current.cursor)
            let job = SyncUploadJob(pairingID: current.pairing.id, file: file, destination: destination)
            try store.transaction {
                try store.enqueue(accountID: client.accountID, kind: "sync.upload", payload: JSONEncoder().encode(job), key: file.id, replayPolicy: .idempotent)
                current.pending[entry.path] = file.id; try save(current)
            }
        }
        let present = Set(entries.map(\.path))
        for path in current.assets.keys where !present.contains(path) && !current.tombstones.contains(path) && current.pairing.policy.exclusion(relativePath: path) == nil {
            if current.pairing.mode == .bidirectional { conflict(&current, path: path, reason: "local_missing_requires_explicit_delete") }
        }
        try save(current)
    }
    public func processUpload(_ payload: Data) async throws {
        let job = try JSONDecoder().decode(SyncUploadJob.self, from: payload)
        if try store.get(Bool.self, namespace: namespace + ":completed", key: job.file.id) == true { return }
        var current = try state(job.pairingID); try validateRoot(current.pairing)
        guard current.phase == "ready", current.token == job.destination.baselineToken else { throw WorkbenchError.conflict("Upload predates current baseline; review required") }
        do {
            let receipt = try await upload.upload(job.file, to: job.destination)
            let assetID = try receipt.requiredString("asset_id"), versionID = try receipt.requiredString("id")
            let remote = try await client.request(JSONValue.self, path: ["assets", assetID]).value
            if remote.object?["current_version_id"]?.string == versionID {
                current.assets[job.file.relativePath] = SyncedAsset(id: assetID, path: job.file.relativePath, versionID: versionID, revision: Int(try remote.requiredInteger("revision")), sha256: job.file.sha256)
            } else {
                // Our immutable version receipt is still successful if another
                // device has committed since. Pull that later version; never
                // replace its baseline with this older upload or replay a write.
                hints.insert(job.pairingID)
            }
            current.pending.removeValue(forKey: job.file.relativePath)
            try store.transaction { try save(current); try store.put(true, namespace: namespace + ":completed", key: job.file.id) }
            try? FileManager.default.removeItem(at: job.file.url)
        } catch {
            if case WorkbenchError.http(410, _) = error { current.phase = "baseline_required"; current.rebuildingExpired = true; current.baseline = nil }
            if case WorkbenchError.http(let status, _) = error, [409,410,412].contains(status) { conflict(&current, path: job.file.relativePath, reason: "upload_requires_reconciliation", preserved: job.file.url) }
            try save(current); throw error
        }
    }
    /// Explicit native/CLI action only. Missing files never automatically invoke this.
    public func enqueueMutation(pairingID: String, path: String, action: String, value: String? = nil) throws {
        let current = try state(pairingID); try validateRoot(current.pairing)
        guard current.phase == "ready", let asset = current.assets[path] else { throw WorkbenchError.conflict("Current asset baseline required") }
        let method: String; let suffix: [String]; let body: JSONValue?
        switch action {
        case "delete": method = "DELETE"; suffix = []; body = nil
        case "rename": guard let value, current.pairing.policy.exclusion(relativePath: value) == nil else { throw WorkbenchError.invalid("Rename target") }; _ = try Self.checkedPath(value, root: current.pairing.directory); method = "PATCH"; suffix = []; body = .object(["path": .string(value)])
        case "restore": guard let value else { throw WorkbenchError.invalid("Historical version required") }; try Identifiers.requireUUID7(value); method = "POST"; suffix = ["restore"]; body = .object(["version_id": .string(value)])
        default: throw WorkbenchError.invalid("Unsupported sync action")
        }
        let job = SyncMutation(id: Identifiers.uuid7(), pairingID: pairingID, assetID: asset.id, revision: asset.revision, method: method, suffix: suffix, body: body)
        try store.enqueue(accountID: client.accountID, kind: "sync.mutation", payload: JSONEncoder().encode(job), key: job.id, replayPolicy: .idempotent)
    }
    public func processMutation(_ payload: Data) async throws {
        let job = try JSONDecoder().decode(SyncMutation.self, from: payload)
        if try store.get(Bool.self, namespace: namespace + ":completed", key: job.id) == true { return }
        let current = try state(job.pairingID); try validateRoot(current.pairing)
        guard current.phase == "ready", Date().timeIntervalSince(current.lastContact) < 3600 else { throw WorkbenchError.conflict("Refresh baseline before mutation") }
        _ = try await client.request(JSONValue.self, method: job.method, path: ["assets", job.assetID] + job.suffix, body: job.body, idempotencyKey: job.id, ifMatch: String(job.revision))
        try store.put(true, namespace: namespace + ":completed", key: job.id); hints.insert(job.pairingID)
    }
    public func restorePreserved(pairingID: String, conflictID: String, newPath: String) throws {
        var current = try state(pairingID); try validateRoot(current.pairing)
        guard current.pairing.policy.exclusion(relativePath: newPath) == nil, !current.tombstones.contains(newPath), let conflict = current.conflicts.first(where: { $0.id == conflictID }), let source = conflict.preservedURL,
              WorkspacePreflight.contains(current.pairing.managedDirectory.path, source.path) else { throw WorkbenchError.permission("Recovery source/path") }
        let destination = try Self.checkedPath(newPath, root: current.pairing.directory, createParents: true)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw WorkbenchError.conflict("Recovery never overwrites an existing entity") }
        try FileManager.default.copyItem(at: source, to: destination)
        let handle = try FileHandle(forWritingTo: destination); defer { try? handle.close() }; try FileDurability.synchronize(handle.fileDescriptor); try FileDurability.synchronizeDirectory(destination.deletingLastPathComponent())
        current.conflicts.removeAll { $0.id == conflictID }; try save(current); hints.insert(pairingID)
    }
}
