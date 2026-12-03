import Foundation
import CryptoKit
import Darwin

public struct LocalMaterial: Codable, Sendable, Identifiable {
    public let id: String
    public var title: String
    public let kind: String
    public let fileName: String
    public let mimeType: String
    public var byteCount: Int64
    public var projectID: String?
    public let createdAt: Date
    public var updatedAt: Date
    public var revision: Int
    public var syncState: String
    public var cloudVersion: JSONValue?
    public var cloudID: String?
    public var cloudRevision: Int?
    public var syncBlocked: Bool?
    public var sourceURL: String?
    public var sourceReference: String?
    public var contentSHA256: String?
    public var adoptedFromID: String?
    public var adoptedFromRevision: Int?
    public var storageName: String
}

/// Scope is supplied by the same native identity owner as local conversations.
/// Bytes are durable before the catalog commits, and revisions prevent lost updates.
public final class LocalMaterialCatalog: @unchecked Sendable {
    public let namespace: String
    public let directory: URL
    public let store: DurableStore
    public let cloudScope: Bool
    public init(store: DurableStore, directory: URL, scope: String, cloudScope: Bool) throws {
        self.store = store; namespace = "materials:" + scope; self.cloudScope = cloudScope
        let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        self.directory = directory.appendingPathComponent(digest, isDirectory: true)
        try FileDurability.makePrivateDirectory(self.directory)
    }
    public func all() throws -> [LocalMaterial] { try store.all(LocalMaterial.self, namespace: namespace).sorted { $0.updatedAt > $1.updatedAt } }
    /// Non-destructively copy materials from prior device-bound namespaces of the
    /// same account into this stable installation-bound catalog so re-login never
    /// hides locally saved notes or files.
    @discardableResult
    public func migrateAccountScopes(accountID: String, rootDirectory: URL) throws -> Int {
        guard cloudScope, !accountID.isEmpty else { return 0 }
        let existingIDs = Set((try all()).map(\.id))
        var migrated = 0
        for candidate in try store.documentNamespaces(prefix: "materials:conversations:") {
            guard candidate != namespace, !candidate.contains(":outbox"), !candidate.contains(":capture-") else { continue }
            let scopeString = String(candidate.dropFirst("materials:".count))
            guard scopeString.hasPrefix("conversations:") else { continue }
            let encoded = String(scopeString.dropFirst("conversations:".count))
            guard let raw = Data(base64Encoded: encoded),
                  let pair = try? JSONDecoder().decode([String].self, from: raw),
                  pair.count == 2, pair[0] == accountID else { continue }
            let legacyDigest = SHA256.hash(data: Data(scopeString.utf8)).map { String(format: "%02x", $0) }.joined()
            let legacyDir = rootDirectory.appendingPathComponent(legacyDigest, isDirectory: true)
            for item in try store.all(LocalMaterial.self, namespace: candidate) where !existingIDs.contains(item.id) {
                let sourceFile = legacyDir.appendingPathComponent(item.storageName)
                guard FileManager.default.fileExists(atPath: sourceFile.path) else { continue }
                let destination = try url(item)
                try FileDurability.makePrivateDirectory(destination.deletingLastPathComponent())
                if !FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.copyItem(at: sourceFile, to: destination)
                }
                try store.put(item, namespace: namespace, key: item.id)
                migrated += 1
            }
        }
        return migrated
    }
    public func contains(_ id: String) throws -> Bool {
        try Identifiers.requireUUID7(id)
        return try store.get(LocalMaterial.self, namespace: namespace, key: id) != nil
    }
    public func record(_ id: String) throws -> LocalMaterial {
        try Identifiers.requireUUID7(id)
        guard let value = try store.get(LocalMaterial.self, namespace: namespace, key: id) else { throw WorkbenchError.permission("资料不属于当前工作区") }; return value
    }
    public func url(_ value: LocalMaterial) throws -> URL {
        let parts = value.storageName.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\0") || $0.contains("\\") }) else { throw WorkbenchError.permission("资料路径无效") }
        let root = directory.resolvingSymlinksInPath(), file = root.appendingPathComponent(value.storageName).standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"), file.resolvingSymlinksInPath() == file else { throw WorkbenchError.permission("资料路径已变成链接，原件保留") }
        return file
    }
    public func saveNote(id: String?, title: String, text: String, revision: Int?, projectID: String?, sourceURL: String?, sourceReference: String?) throws -> LocalMaterial {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 512, text.utf8.count <= 1024 * 1024 else { throw WorkbenchError.invalid("标题不能为空，笔记最多 1 MB") }
        return try store.transaction {
            let now = Date(); var value: LocalMaterial
            if let id {
                value = try record(id)
                guard value.kind == "note", value.revision == revision else { throw WorkbenchError.conflict("资料已在其他窗口更新，请重新打开后编辑") }
                value.revision += 1; value.title = title; value.updatedAt = now
            } else {
                value = LocalMaterial(id: Identifiers.uuid7(), title: title, kind: "note", fileName: "note.md", mimeType: "text/markdown", byteCount: 0, projectID: projectID, createdAt: now, updatedAt: now, revision: 1, syncState: cloudScope ? "pending" : "local", storageName: "")
            }
            value.storageName = value.id + "/" + UUID().uuidString + "/note.md"
            let bytes = Data(text.utf8); try FileDurability.writeAtomically(bytes, to: url(value))
            value.contentSHA256 = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            value.syncBlocked = nil; value.byteCount = Int64(bytes.count); value.projectID = projectID; value.sourceURL = sourceURL; value.sourceReference = sourceReference; value.syncState = cloudScope ? "pending" : "local"
            try store.put(value, namespace: namespace, key: value.id); return value
        }
    }
    public func importFile(_ source: URL, mimeType: String, projectID: String?) throws -> LocalMaterial {
        let name = source.lastPathComponent
        guard !name.isEmpty, name.utf8.count <= 255 else { throw WorkbenchError.invalid("文件名无效") }
        let descriptor = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw WorkbenchError.io("open import", errno) }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true); defer { try? input.close() }
        var before = stat(); guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_size <= 512 * 1024 * 1024 else { throw WorkbenchError.invalid("请选择 512 MB 以内的普通文件") }
        let now = Date(), id = Identifiers.uuid7()
        var value = LocalMaterial(id: id, title: name, kind: "file", fileName: name, mimeType: mimeType, byteCount: before.st_size, projectID: projectID, createdAt: now, updatedAt: now, revision: 1, syncState: cloudScope ? "pending" : "local", storageName: id + "/" + name)
        let destination = try url(value); try FileDurability.makePrivateDirectory(destination.deletingLastPathComponent())
        let outputFD = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard outputFD >= 0 else { throw WorkbenchError.io("create import", errno) }
        let output = FileHandle(fileDescriptor: outputFD, closeOnDealloc: true); defer { try? output.close() }
        var count: Int64 = 0; var hash = SHA256()
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            count += Int64(chunk.count); guard count <= before.st_size else { throw WorkbenchError.conflict("导入期间文件发生变化") }; hash.update(data: chunk); try output.write(contentsOf: chunk)
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0, count == before.st_size, before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw WorkbenchError.conflict("导入期间文件发生变化，原文件保持不变") }
        try FileDurability.synchronize(outputFD)
        value.contentSHA256 = hash.finalize().map { String(format: "%02x", $0) }.joined()
        try store.put(value, namespace: namespace, key: id); return value
    }
    public func assign(_ id: String, projectID: String?, revision: Int?) throws -> LocalMaterial {
        try store.transaction {
            var value = try record(id); guard value.revision == revision else { throw WorkbenchError.conflict("资料已更新，请刷新后重新归属") }
            value.syncBlocked = nil; value.projectID = projectID; value.revision += 1; value.updatedAt = Date(); value.syncState = cloudScope ? "pending" : "local"
            try store.put(value, namespace: namespace, key: id); return value
        }
    }
    public func preview(_ id: String, maximumBytes: Int = 256 * 1024) throws -> String? {
        let value = try record(id); guard value.byteCount <= maximumBytes else { return nil }
        let data = try Data(contentsOf: url(value)); guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else { return nil }; return text
    }
    public func preference(_ key: String) throws -> JSONValue? { try validPreference(key); return try store.get(JSONValue.self, namespace: namespace + ":preferences", key: key) }
    public func setPreference(_ key: String, value: JSONValue) throws {
        try validPreference(key); guard try JSONEncoder().encode(value).count <= 256 * 1024 else { throw WorkbenchError.invalid("草稿过大") }
        try store.put(value, namespace: namespace + ":preferences", key: key)
    }
    private func validPreference(_ key: String) throws { guard key.range(of: "^[A-Za-z0-9_.:-]{1,100}$", options: .regularExpression) != nil else { throw WorkbenchError.invalid("设置键无效") } }
}
