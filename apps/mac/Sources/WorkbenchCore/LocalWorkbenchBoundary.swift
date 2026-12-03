import Foundation

public enum LocalWorkbenchOrigin {
    public static let url = URL(string: "fde-workbench://local/index.html")!
    public static func allows(_ url: URL) -> Bool {
        url.scheme == "fde-workbench" && url.host == "local" && url.user == nil && url.password == nil && url.port == nil && url.path == "/index.html" && url.query == nil
    }
    public static func executionMessage(_ body: Any, source: URL, topFrame: Bool) throws -> ExecutionIntent {
        guard allows(source), topFrame, let fields = body as? [String: Any], Set(fields.keys) == ["run_id", "action"],
              let id = fields["run_id"] as? String, let action = fields["action"] as? String, ["start", "open"].contains(action) else { throw WorkbenchError.permission("Local execution intent denied") }
        try Identifiers.requireUUID7(id)
        return try ExecutionIntent.deepLink(URL(string: "fdewb://execution/" + id + "/" + action)!)
    }
    public static func resourcePath(_ url: URL) throws -> String {
        guard url.scheme == "fde-workbench", url.host == "local", url.user == nil, url.password == nil, url.port == nil, url.query == nil,
              !url.path.contains("\\"), !url.path.contains("\0"), !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              !url.absoluteString.lowercased().contains("%2e"), !url.absoluteString.lowercased().contains("%2f"),
              url.path.utf8.count <= 1024 else { throw WorkbenchError.permission("Local resource denied") }
        let path = String(url.path.dropFirst())
        guard !path.isEmpty else { throw WorkbenchError.permission("Local resource denied") }; return path
    }
}

public struct WorkbenchBridgeRequest: Decodable, Sendable {
    public let id: String
    public let op: String
    public let expectedActorID: String?
    public let path: String?
    public let method: String?
    public let body: JSONValue?
    public let revision: Int?
    public let key: String?
    public let versionID: String?
    public let uploadID: String?
    public let assetID: String?
    public let baseVersionID: String?
    public let assetRevision: Int?
    public let audience: String?
    public let materialID: String?
    public let projectID: String?
    public let title: String?
    public let text: String?
    public let sourceURL: String?
    public let sourceReference: String?
    public let mode: String?
    public let files: [NativeAgentBridgeRequest.AttachedFile]?
    public static func decode(_ body: Any) throws -> Self {
        let keys: Set<String> = ["id", "op", "expectedActorID", "path", "method", "body", "revision", "key", "versionID", "uploadID", "assetID", "baseVersionID", "assetRevision", "audience", "materialID", "projectID", "title", "text", "sourceURL", "sourceReference", "mode", "files"]
        guard let object = body as? [String: Any], Set(object.keys).isSubset(of: keys) else { throw WorkbenchError.invalid("未知工作台字段") }
        let data = try JSONSerialization.data(withJSONObject: body)
        guard data.count <= 15 * 1024 * 1024 else { throw WorkbenchError.invalid("工作台请求过大") }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard UUID(uuidString: value.id) != nil,
              ["assetUpload", "assetUploadRead", "assetUploadsList", "assetDownload", "assetExport", "preferencesGet", "preferencesSet", "bootstrap", "request", "materialsList", "materialRead", "materialSave", "importFiles", "materialAssign", "materialOpen", "materialPreview", "capturePromptClaim", "captureStart", "captureStop", "capturePause", "captureMark", "status", "openCloud", "openSettings", "nativeLogin", "openTerminal", "openSync"].contains(value.op),
              (value.title?.utf8.count ?? 0) <= 512, (value.text?.utf8.count ?? 0) <= 1024 * 1024,
              (value.sourceReference?.utf8.count ?? 0) <= 4096, (value.files?.count ?? 0) <= 20 else { throw WorkbenchError.invalid("工作台请求不符合约定") }
        if let url = value.sourceURL { _ = try TerminalBoundary.link(url) }
        for id in [value.uploadID, value.assetID, value.baseVersionID].compactMap({ $0 }) { try Identifiers.requireUUID7(id) }
        if let revision = value.assetRevision, revision < 1 { throw WorkbenchError.invalid("Asset revision") }
        if let audience = value.audience, !["private", "internal"].contains(audience) { throw WorkbenchError.invalid("Asset audience") }
        if let id = value.versionID { try Identifiers.requireUUID7(id) }
        if let id = value.materialID { try Identifiers.requireUUID7(id) }
        if let id = value.projectID, !id.isEmpty { try Identifiers.requireUUID7(id) }
        if let revision = value.revision, revision < 1 { throw WorkbenchError.invalid("资料版本无效") }
        return value
    }
}

/// A narrow API proxy: URL, credentials, auth/admin paths and headers remain native-owned.
public struct WorkbenchCloudRequest: Sendable {
    public let path: [String]
    public let query: [URLQueryItem]
    public let method: String
    public let body: JSONValue?
    public let key: String?
    public let revision: String?
    public init(_ request: WorkbenchBridgeRequest) throws {
        guard let raw = request.path, raw.utf8.count <= 4096, raw.hasPrefix("/v1/"), !raw.contains("\\"), !raw.contains("#"),
              let components = URLComponents(string: raw), components.scheme == nil, components.host == nil, !components.percentEncodedPath.contains("%"),
              let method = request.method, ["GET", "POST", "PUT", "PATCH", "DELETE"].contains(method) else { throw WorkbenchError.permission("仅支持受限的工作台 API 路径") }
        let path = components.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst(2).map(String.init)
        let allowed: Set<String> = ["projects", "inbox", "materials", "personas", "artifacts", "assets", "tasks", "activities", "briefs", "recording-sessions", "agent-sessions", "notifications", "requirements", "submissions", "material-requests", "releases", "scope-changes", "milestones", "conversations", "messages", "executions", "bindings", "agent-history", "agent-runs", "code-links", "model-invocations", "jobs", "ingestion", "capture", "devices", "search", "events", "invitations", "radar"]
        let denied: Set<String> = ["auth", "admin", "management", "users", "members", "invitations", "credentials", "tokens", "handoffs", "roles", "permissions"]
        let projectScoped = path.count >= 3 && path[0] == "projects" && (try? Identifiers.requireUUID7(path[1])) != nil
        let memberRoute = projectScoped && ((path.count == 3 && ["members", "member-options", "customer-contacts"].contains(path[2]) && method == "GET") || (path.count == 4 && ["members", "customer-contacts"].contains(path[2]) && method == "PUT" && (try? Identifiers.requireUUID7(path[3])) != nil))
        let inviteRoute = path == ["invitations"] && method == "POST" && request.body?.object?["project_id"]?.string.map({ (try? Identifiers.requireUUID7($0)) != nil }) == true
        let sessionAssignRoute = path.count == 3 && path[0] == "agent-sessions" && (try? Identifiers.requireUUID7(path[1])) != nil && path[2] == "assign" && method == "POST"
        guard let root = path.first, allowed.contains(root), path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") && (!denied.contains($0) || (memberRoute && $0 == "members") || (inviteRoute && $0 == "invitations")) }),
              (!["agent-sessions", "devices", "capture"].contains(root) || method == "GET" || sessionAssignRoute),
              (!path.contains(where: { ["member-options", "customer-contacts"].contains($0) }) || memberRoute),
              (request.body.map { (try? JSONEncoder().encode($0).count) ?? Int.max } ?? 0) <= 2 * 1024 * 1024,
              method != "GET" || request.body == nil else { throw WorkbenchError.permission("此 API 操作不在本地工作台权限内") }
        if let key = request.key {
            guard (8...200).contains(key.count), key.utf8.count <= 200, !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw WorkbenchError.invalid("Idempotency-Key must be 8–200 safe characters") }
        }
        self.path = path; query = components.queryItems ?? []; self.method = method; body = request.body; key = request.key; revision = request.revision.map(String.init)
    }
}
