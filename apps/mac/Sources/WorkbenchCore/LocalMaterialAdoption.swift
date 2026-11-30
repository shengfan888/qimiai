import Foundation
import CryptoKit
import Darwin

/// Explicit adoption makes a distinct account-owned copy. The stable account
/// catalog survives native re-login with a new device ID; ordinary device catalogs
/// and the installation's anonymous originals retain their existing ownership.
public final class LocalMaterialAdoption: @unchecked Sendable {
    private struct Plan: Codable {
        let accountID: String
        let sourceNamespace: String
        let sourceID: String
        let sourceRevision: Int
        let sourceSHA256: String
        let sourceStorageName: String
        let projectID: String
        let copy: LocalMaterial
    }
    public let source: LocalMaterialCatalog
    public let catalog: LocalMaterialCatalog
    public let accountID: String
    public init(source: LocalMaterialCatalog, accountID: String) throws {
        try Identifiers.requireUUID7(accountID)
        guard !source.cloudScope else { throw WorkbenchError.permission("仅可认领本机匿名资料") }
        self.source = source; self.accountID = accountID
        catalog = try LocalMaterialCatalog(store: source.store, directory: source.directory.deletingLastPathComponent(), scope: "adopted-account:" + accountID, cloudScope: true)
    }
    /// This is the only method that publishes a pending item. Merely constructing,
    /// listing or reading a workspace never claims or uploads an anonymous source.
    public func adopt(_ id: String, revision: Int?, projectID: String) throws -> LocalMaterial {
        try Identifiers.requireUUID7(id); try Identifiers.requireUUID7(projectID)
        guard let revision, revision > 0 else { throw WorkbenchError.conflict("请先刷新资料修订再归入项目") }
        let namespace = catalog.namespace + ":adoptions"
        let sourceScope = SHA256.hash(data: Data(source.namespace.utf8)).map { String(format: "%02x", $0) }.joined()
        let key = sourceScope + ":" + id + ":" + String(revision)
        // Freeze and verify bytes with the existing double-read staging primitive.
        // This uses the same safety exclusions as the eventual private uploader.
        let (plan, staged) = try source.store.transaction { () throws -> (Plan, StagedFile) in
            let value = try source.record(id)
            guard value.revision == revision, ["note", "file"].contains(value.kind) else { throw WorkbenchError.conflict("匿名原件已更新，请重新打开后选择项目") }
            _ = try source.url(value)
            let staged = try StableStaging.stage(root: source.directory, relativePath: value.storageName,
                                                stagingDirectory: catalog.directory.appendingPathComponent("adoption-staging"), maximumBytes: 512 * 1024 * 1024)
            do {
                guard staged.size == value.byteCount, value.contentSHA256 == nil || value.contentSHA256 == staged.sha256 else { throw WorkbenchError.conflict("匿名原件内容或大小已改变，请重新导入后归属") }
                if let saved = try source.store.get(Plan.self, namespace: namespace, key: key) {
                    guard saved.accountID == accountID, saved.sourceNamespace == source.namespace,
                          saved.sourceID == id, saved.sourceRevision == revision,
                          saved.sourceStorageName == value.storageName, saved.sourceSHA256 == staged.sha256 else { throw WorkbenchError.conflict("匿名原件与已保存的认领计划不符，原件和副本均保留") }
                    guard saved.projectID == projectID else { throw WorkbenchError.conflict("此修订已有账号副本，请在该副本中修改项目") }
                    return (saved, staged)
                }
                let copyID = Identifiers.uuid7()
                let copy = LocalMaterial(id: copyID, title: value.title, kind: value.kind, fileName: value.fileName, mimeType: value.mimeType,
                                         byteCount: value.byteCount, projectID: projectID, createdAt: value.createdAt, updatedAt: Date(), revision: 1, syncState: "pending",
                                         sourceURL: value.sourceURL, sourceReference: value.sourceReference,
                                         contentSHA256: staged.sha256, adoptedFromID: id, adoptedFromRevision: revision, storageName: copyID + "/" + value.fileName)
                let plan = Plan(accountID: accountID, sourceNamespace: source.namespace, sourceID: id, sourceRevision: revision,
                                sourceSHA256: staged.sha256, sourceStorageName: value.storageName, projectID: projectID, copy: copy)
                // The identity and original revision are durable before the account
                // copy becomes visible to LocalMaterialSync. Interrupted attempts reuse it.
                try source.store.put(plan, namespace: namespace, key: key)
                return (plan, staged)
            } catch { try? FileManager.default.removeItem(at: staged.url); throw error }
        }
        defer { try? FileManager.default.removeItem(at: staged.url) }
        return try source.store.transaction {
            let current = try source.record(id)
            guard current.revision == revision, current.storageName == plan.sourceStorageName,
                  try FileDurability.sha256(source.url(current)) == plan.sourceSHA256 else { throw WorkbenchError.conflict("匿名原件在复制期间更新，请重新打开后归属") }
            if try catalog.contains(plan.copy.id) {
                // Keep any current edit, cloud receipt or uncertain outbox exactly
                // as it is. Retrying adoption never creates a second network job.
                return try catalog.record(plan.copy.id)
            }
            let destination = try catalog.url(plan.copy)
            try FileDurability.makePrivateDirectory(destination.deletingLastPathComponent())
            if FileManager.default.fileExists(atPath: destination.path) {
                guard try FileDurability.sha256(destination) == plan.sourceSHA256 else { throw WorkbenchError.conflict("认领副本已改变，未覆盖任何文件") }
            } else {
                guard rename(staged.url.path, destination.path) == 0 else { throw WorkbenchError.io("seal adopted material", errno) }
                try FileDurability.synchronizeDirectory(destination.deletingLastPathComponent())
            }
            try catalog.store.put(plan.copy, namespace: catalog.namespace, key: plan.copy.id)
            return plan.copy
        }
    }
}

/// The native boundary explicitly supplies only this account's catalog and the
/// installation's anonymous catalog. Another account is never a fallback lookup.
public struct LocalMaterialWorkspace: Sendable {
    public let current: LocalMaterialCatalog
    public let anonymous: LocalMaterialCatalog
    public let adoption: LocalMaterialAdoption?
    public init(current: LocalMaterialCatalog, anonymous: LocalMaterialCatalog, accountID: String?) throws {
        guard !anonymous.cloudScope, current.cloudScope == (accountID != nil) else { throw WorkbenchError.invalid("Material workspace identity") }
        self.current = current; self.anonymous = anonymous
        adoption = try accountID.map { try LocalMaterialAdoption(source: anonymous, accountID: $0) }
    }
    public var catalogs: [LocalMaterialCatalog] {
        guard let adoption else { return [current] }
        return [current, adoption.catalog, anonymous]
    }
    public func catalog(for id: String) throws -> LocalMaterialCatalog {
        for catalog in catalogs where try catalog.contains(id) { return catalog }
        throw WorkbenchError.permission("资料不属于当前账号或本机匿名空间")
    }
    public func assign(_ id: String, projectID: String?, revision: Int?) throws -> LocalMaterial {
        let catalog = try catalog(for: id)
        if !catalog.cloudScope {
            let value = try catalog.record(id)
            guard value.revision == revision else { throw WorkbenchError.conflict("匿名原件已更新，请重新打开后归属") }
            guard let projectID, !projectID.isEmpty else { return value }
            guard let adoption else { throw WorkbenchError.unavailable("not_connected：请先连接要归属的账号，原件仍保留本机") }
            return try adoption.adopt(id, revision: revision, projectID: projectID)
        }
        return try catalog.assign(id, projectID: projectID, revision: revision)
    }
}
