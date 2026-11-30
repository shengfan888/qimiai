import AppKit
import UniformTypeIdentifiers
import WorkbenchCore

@MainActor final class DesktopWorkbenchAdapter {
    private let catalog: () throws -> LocalMaterialCatalog
    private let client: () -> BackendClient?
    private let uploads: () throws -> LocalAssetUploadQueue
    init(catalog: @escaping () throws -> LocalMaterialCatalog, client: @escaping () -> BackendClient?, uploads: @escaping () throws -> LocalAssetUploadQueue) { self.catalog = catalog; self.client = client; self.uploads = uploads }
    private func json<T: Encodable>(_ value: T) throws -> JSONValue {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return try JSONDecoder().decode(JSONValue.self, from: encoder.encode(value))
    }
    private func output(_ value: LocalMaterial) throws -> JSONValue {
        var fields = try json(value).object ?? [:]
        for key in ["storageName", "cloudRevision", "syncBlocked"] { fields.removeValue(forKey: key) }
        return .object(fields)
    }
    func handle(_ request: WorkbenchBridgeRequest) async throws -> JSONValue {
        let catalog = try catalog()
        switch request.op {
        case "assetUploadRead": return try await uploads().read(request.uploadID ?? "")
        case "assetUploadsList": return try await uploads().all()
        case "assetUpload":
            guard client() != nil, let audience = request.audience else { throw WorkbenchError.unavailable("not_connected：请先连接云端账号并选择可见范围") }
            let source: URL; let mime: String
            if let materialID = request.materialID {
                let material = try catalog.record(materialID); source = try catalog.url(material); mime = material.mimeType
            } else {
                let panel = NSOpenPanel(); panel.title = request.assetID == nil ? "上传项目资料" : "上传新的固定版本"; panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = false
                panel.message = audience == "internal" ? "此资料将按你选择的项目内部权限上传。" : "此资料以本人私有范围上传。"
                guard panel.runModal() == .OK, let selected = panel.url else { throw WorkbenchError.invalid("已取消上传选择") }
                guard try self.catalog().namespace == catalog.namespace else { throw WorkbenchError.permission("identity_changed：账号已变化") }
                source = selected; mime = UTType(filenameExtension: selected.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            }
            let destination = try UploadDestination(projectID: request.projectID, assetID: request.assetID, baseVersionID: request.baseVersionID, assetRevision: request.assetRevision, audience: audience, mediaType: mime)
            return try await uploads().enqueue(source: source, destination: destination)
        case "assetDownload", "assetExport":
            guard let client = client(), let versionID = request.versionID else { throw WorkbenchError.unavailable("not_connected：请先连接云端账号") }
            var destination: URL?
            if request.op == "assetExport" {
                let panel = NSSavePanel(); panel.title = "下载资料到本机"; panel.nameFieldStringValue = "asset-" + versionID
                guard panel.runModal() == .OK, let selected = panel.url else { return .object(["saved": .bool(false)]) }
                destination = selected
            }
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("fde-asset-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let downloaded = try await client.downloadAsset(versionID: versionID, directory: temporary, maximumBytes: destination == nil ? 16 * 1024 * 1024 : 4_294_967_296)
            guard try self.catalog().namespace == catalog.namespace else { throw WorkbenchError.permission("identity_changed：账号已变化，未交付下载") }
            if let destination {
                // Stage beside the selected destination so final replacement is atomic.
                let staging = destination.deletingLastPathComponent().appendingPathComponent(".fde-download-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: staging) }
                try FileManager.default.copyItem(at: downloaded.file, to: staging)
                if FileManager.default.fileExists(atPath: destination.path) { _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging) }
                else { try FileManager.default.moveItem(at: staging, to: destination) }
                return .object(["saved": .bool(true)])
            }
            return .object(["mimeType": .string(downloaded.mimeType), "fileName": .string(downloaded.fileName), "data": .string(try Data(contentsOf: downloaded.file).base64EncodedString())])
        case "preferencesGet": return .object(["value": try catalog.preference(request.key ?? "") ?? .null])
        case "preferencesSet": try catalog.setPreference(request.key ?? "", value: request.body ?? .null); return .object(["saved": .bool(true)])
        case "materialsList":
            let items = try catalog.all().filter { request.projectID == nil || $0.projectID == request.projectID }
            return .object(["items": .array(try items.map(output))])
        case "materialRead":
            let value = try catalog.record(request.materialID ?? "")
            var fields: [String: JSONValue] = ["material": try output(value), "markers": .array([])]
            if value.kind == "note", let text = try catalog.preview(value.id, maximumBytes: 1024 * 1024) { fields["text"] = .string(text) }
            return .object(fields)
        case "materialSave":
            return try output(catalog.saveNote(id: request.materialID, title: request.title ?? "", text: request.text ?? "", revision: request.revision, projectID: request.projectID, sourceURL: request.sourceURL, sourceReference: request.sourceReference))
        case "materialAssign": return try output(catalog.assign(request.materialID ?? "", projectID: request.projectID.flatMap { $0.isEmpty ? nil : $0 }, revision: request.revision))
        case "materialOpen":
            let value = try catalog.record(request.materialID ?? ""); NSWorkspace.shared.activateFileViewerSelecting([try catalog.url(value)])
            return .object(["opened": .bool(true)])
        case "materialPreview":
            let value = try catalog.record(request.materialID ?? ""); var fields: [String: JSONValue] = ["mimeType": .string(value.mimeType)]
            if let text = try catalog.preview(value.id) { fields["text"] = .string(text) } else { fields["unsupported"] = .bool(true) }
            return .object(fields)
        case "importFiles":
            var urls: [URL] = []; var temporary: URL?
            defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
            if let files = request.files {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("fde-import-" + UUID().uuidString); temporary = root; try FileDurability.makePrivateDirectory(root)
                var total = 0
                for (index, file) in files.enumerated() {
                    guard !file.name.isEmpty, ![".", ".."].contains(file.name), !file.name.contains("/"), !file.name.contains("\\"), !file.name.contains("\0"), file.name.utf8.count <= 255,
                          let data = Data(base64Encoded: file.data) else { throw WorkbenchError.invalid("附件格式无效") }
                    total += data.count; guard total <= 10 * 1024 * 1024 else { throw WorkbenchError.invalid("拖入文件合计最多 10 MB；大文件请使用原生导入") }
                    let url = root.appendingPathComponent(String(index)).appendingPathComponent(file.name); try FileDurability.writeAtomically(data, to: url); urls.append(url)
                }
            } else {
                let panel = NSOpenPanel(); panel.title = "导入本地资料"; panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
                guard panel.runModal() == .OK else { return .object(["items": .array([])]) }
                guard try self.catalog().namespace == catalog.namespace else { throw WorkbenchError.permission("账号已变化，未导入资料") }
                guard panel.urls.count <= 20 else { throw WorkbenchError.invalid("每次最多导入 20 个文件") }; urls = panel.urls
            }
            var items: [JSONValue] = []
            for url in urls {
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                items.append(try output(catalog.importFile(url, mimeType: mime, projectID: request.projectID)))
            }
            return .object(["items": .array(items)])
        case "request":
            let authorized = try WorkbenchCloudRequest(request)
            guard let client = client() else { throw WorkbenchError.unavailable("not_connected：尚未连接云端账号，本地功能仍可使用") }
            let cacheKey = request.path ?? ""
            do {
                let response = try await client.workbenchRequest(authorized)
                var headers: [String: JSONValue] = [:]; if let etag = response.etag { headers["etag"] = .string(etag) }
                if authorized.method == "GET", authorized.path == ["projects"], response.status == 200 { try catalog.store.put(response.value, namespace: catalog.namespace + ":project-cache", key: cacheKey) }
                return .object(["status": .integer(Int64(response.status)), "body": response.value, "headers": .object(headers)])
            } catch {
                if authorized.method == "GET", authorized.path == ["projects"], let value = try catalog.store.get(JSONValue.self, namespace: catalog.namespace + ":project-cache", key: cacheKey) {
                    var body = value.object ?? [:]; body["_local_cache"] = .bool(true); body["_cache_notice"] = .string("云端暂不可用，显示此账号上次的项目清单")
                    return .object(["status": .integer(200), "body": .object(body)])
                }
                throw error
            }
        default: throw WorkbenchError.invalid("工作台操作不受支持")
        }
    }
}
