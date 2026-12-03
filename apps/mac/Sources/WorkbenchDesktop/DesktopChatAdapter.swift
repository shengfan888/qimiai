import AppKit
import Foundation
import WorkbenchCore
import CryptoKit

private struct ChatMessage: Codable {
    var id: String
    var role: String
    var text: String
    var createdAt = Date()
    var truncated: Bool? = nil
    var fullLength: Int? = nil
    var fullTextPath: String? = nil
}
private struct ChatAttachment: Codable {
    var id: String
    var name: String
    var path: String
}
private struct ChatDocument: Codable {
    var messages: [ChatMessage] = []
    var attachments: [ChatAttachment] = []
}

@MainActor final class DesktopChatAdapter {
    private let catalog: () throws -> ConversationCatalog
    private let changed: () -> Void
    private let backend: () -> BackendClient?
    private let installer: CLIInstaller
    private var workspaces: [String: URL] = [:]
    private let nativeHistory = NativeSessionHistory()
    private var historySources: [String: NativeSessionSource] = [:]
    private var processes: [String: StructuredProcess] = [:]
    private var dshConnections: [String: DSHACPConnection] = [:]
    private var dshConnectionAccess: [String: Bool] = [:]
    private struct DSHInitialization {
        let token: UUID
        let task: Task<DSHACPConnection, Error>
    }
    private var dshInitializations: [String: DSHInitialization] = [:]
    private var configuring: Set<String> = []
    private var dshTurns: [String: String] = [:]
    private var dshRunning: Set<String> = []
    private var dshCancelled: Set<String> = []
    private var dshSendTasks: [String: Task<Void, Never>] = [:]
    private var completed: Set<String> = []
    private var failed: Set<String> = []
    private var pendingSaves: [String: Task<Void, Never>] = [:]
    private var runCatalogs: [String: ConversationCatalog] = [:]
    private var shutdown: Task<Void, Never>?
    private var documents: [String: ChatDocument] = [:]
    private var generation = 0
    private var browsers: [PreviewBrowser] = []
    init(catalog: @escaping () throws -> ConversationCatalog, changed: @escaping () -> Void, backend: @escaping () -> BackendClient? = { nil }, installer: CLIInstaller = CLIInstaller()) { self.catalog = catalog; self.changed = changed; self.backend = backend; self.installer = installer }

    private func json<T: Encodable>(_ value: T) throws -> JSONValue {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return try JSONDecoder().decode(JSONValue.self, from: encoder.encode(value))
    }
    private func record(_ id: String?) throws -> LocalConversation {
        guard let id, let value = try catalog().record(id) else { throw WorkbenchError.invalid("未找到当前账号的会话") }
        return value
    }
    private func document(_ id: String) throws -> ChatDocument {
        if let value = documents[id] { return value }
        let data = try catalog().messageData(id)
        let value = try data.map { try JSONDecoder().decode(ChatDocument.self, from: $0) } ?? ChatDocument()
        documents[id] = value; return value
    }
    private func save(_ value: ChatDocument, id: String) throws {
        try catalog().saveMessageData(JSONEncoder().encode(value), id: id)
        documents[id] = value
    }
    private func output(_ record: LocalConversation) throws -> JSONValue {
        var row = try json(record).object ?? [:]
        row["running"] = .bool(isRunning(record.id))
        row["structured"] = .bool(try catalog().messageData(record.id) != nil)
        return .object(row)
    }
    private func isRunning(_ id: String) -> Bool { processes[id] != nil || dshRunning.contains(id) }
    func handle(_ request: NativeAgentBridgeRequest) async throws -> JSONValue {
        guard shutdown == nil else { throw WorkbenchError.unavailable("正在结束当前账号的会话") }
        let scope = try catalog().namespace
        switch request.op {
        case "historyList":
            guard let token = request.workspaceToken, let directory = workspaces[token],
                  let tool = LocalCLITool(rawValue: request.tool ?? ""), [.claude, .codex].contains(tool) else {
                throw WorkbenchError.invalid("先选择本机工作区，再读取 Claude 或 Codex 历史")
            }
            let epoch = generation
            let page = try await nativeHistory.list(tool: tool, workspace: directory, cursor: request.cursor, limit: request.limit ?? 50)
            guard generation == epoch, try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，未载入历史") }
            var items: [JSONValue] = []
            for source in page.items {
                while historySources.count >= 500, let key = historySources.keys.first { historySources.removeValue(forKey: key) }
                let sourceToken = UUID().uuidString; historySources[sourceToken] = source
                var row = try json(source).object ?? [:]; row["sourceToken"] = .string(sourceToken)
                items.append(.object(row))
            }
            return .object(["items": .array(items), "nextCursor": page.nextCursor.map(JSONValue.string) ?? .null,
                            "notice": page.notice.map(JSONValue.string) ?? .null])
        case "historyRead", "historyOpen":
            guard let token = request.sourceToken, let source = historySources[token] else { throw WorkbenchError.invalid("历史选择已失效，请重新读取列表") }
            let epoch = generation
            let history = try await nativeHistory.read(source: source)
            guard generation == epoch, try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，未载入历史") }
            if request.op == "historyRead" { return try json(history) }
            guard history.complete else { throw WorkbenchError.unavailable("这段历史尚不能完整导入，请先只读查看；原 CLI 会话未改变") }
            if let existing = try catalog().all().first(where: {
                $0.tool == source.tool.rawValue && $0.providerSessionID == source.sessionID && $0.workspace == source.workspace
            }) { return try output(existing) }
            let options = LocalCLIOptions(tool: source.tool, fullAccess: request.fullAccess ?? true)
            _ = try options.executable()
            try confirm(options, workspace: source.workspace)
            guard generation == epoch, try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，未打开会话") }
            var value = LocalConversation(title: source.title.isEmpty ? "已有 CLI 会话" : String(source.title.prefix(120)),
                tool: source.tool.rawValue, workspace: source.workspace, projectID: request.projectID,
                options: options, providerSessionID: source.sessionID)
            value.state = .stopped; value.nativeHistoryImport = true; value.cloudSyncEnabled = request.cloudSyncEnabled ?? false
            let messages = history.messages.map { ChatMessage(id: $0.id, role: $0.role, text: $0.text, createdAt: $0.createdAt ?? Date()) }
            guard Set(messages.map(\.id)).count == messages.count,
                  messages.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 200 && ["user", "assistant", "tool", "error", "system"].contains($0.role) }) else {
                throw WorkbenchError.invalid("历史消息无法安全映射，原 CLI 会话未改变")
            }
            let doc = ChatDocument(messages: messages)
            let encoded = try JSONEncoder().encode(doc)
            guard encoded.count <= 4 * 1024 * 1024 else { throw WorkbenchError.unavailable("历史超过当前本机编辑上限，请保留在原 CLI 中继续；未截断导入") }
            try catalog().save(value, messages: encoded); documents[value.id] = doc; changed()
            return try output(value)
        case "personas", "persona":
            guard let client = backend() else { throw WorkbenchError.unavailable("连接账号后可读取云端角色；已有本机职能仍可使用") }
            var path = ["personas"]
            if request.op == "persona" {
                guard let id = request.personaID, !id.isEmpty else { throw WorkbenchError.invalid("请选择角色") }
                path.append(id)
            }
            let result = try await client.request(JSONValue.self, method: "GET", path: path,
                query: request.op == "personas" ? request.projectID.map { [URLQueryItem(name: "project_id", value: $0)] } ?? [] : []).value
            guard try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化") }
            return result
        case "openBrowser":
            let url = try TerminalBoundary.link(request.text ?? "")
            browsers.removeAll { $0.window?.isVisible != true }
            guard browsers.count < 12 else { throw WorkbenchError.unavailable("请先关闭一个网页预览窗口") }
            browsers.append(PreviewBrowser(url: url))
            return .object(["opened": .bool(true)])
        case "installStatus":
            let list = await installer.allStatuses()
            return .object(["items": try json(list)])
        case "installCLI":
            if let raw = request.tool, let tool = LocalCLITool(rawValue: raw), tool != .shell {
                let status = await installer.startInstall(tool)
                return try json(status)
            }
            await installer.ensureAllMissingInBackground()
            return .object(["items": try json(await installer.allStatuses())])
        case "capabilities":
            guard let tool = LocalCLITool(rawValue: request.tool ?? ""), tool != .shell else { throw WorkbenchError.invalid("请选择受支持的 CLI") }
            let existing = try request.conversationID.map { try record($0) }
            if let existing, existing.tool != tool.rawValue { throw WorkbenchError.invalid("会话与 CLI 不一致") }
            let directory: URL?
            if let existing { directory = URL(fileURLWithPath: existing.workspace) }
            else if let token = request.workspaceToken { guard let chosen = workspaces[token] else { throw WorkbenchError.permission("工作区选择已失效") }; directory = chosen }
            else { directory = nil }
            let capabilities: LocalCLICapabilities
            if tool == .dsh, let existing {
                guard !configuring.contains(existing.id) else { throw WorkbenchError.conflict("正在更新 DSH 会话设置") }
                let connection = try await dshConnection(existing)
                guard let metadata = await connection.metadata() else { throw WorkbenchError.unavailable("DSH 尚未返回会话选项") }
                capabilities = LocalCLICapabilities.dshSession(metadata)
            } else { capabilities = await LocalCLICapabilities.inspect(tool: tool, directory: directory) }
            guard try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化") }
            return try json(capabilities)
        case "list": return .object(["items": .array(try catalog().all().map(output))])
        case "chooseWorkspace":
            let panel = NSOpenPanel(); panel.title = "选择 Agent 工作区"; panel.prompt = "选择工作区"; panel.canChooseDirectories = true; panel.canChooseFiles = false
            guard panel.runModal() == .OK, var url = panel.url else { throw WorkbenchError.invalid("已取消目录选择") }
            guard try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，请重新选择") }
            if let name = request.directoryName, !name.isEmpty {
                guard name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.contains("\0"), name.utf8.count <= 200 else { throw WorkbenchError.invalid("请填写一个子目录名称") }
                url = url.appendingPathComponent(name, isDirectory: true)
                guard !FileManager.default.fileExists(atPath: url.path) else { throw WorkbenchError.conflict("该目录已存在，请直接选择它") }
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            url = url.resolvingSymlinksInPath(); let token = UUID().uuidString; workspaces[token] = url
            return .object(["token": .string(token), "path": .string(url.path)])
        case "create":
            guard let token = request.workspaceToken, let directory = workspaces[token], let tool = LocalCLITool(rawValue: request.tool ?? ""), tool != .shell else { throw WorkbenchError.invalid("先选择本机目录与可用 CLI") }
            let options = LocalCLIOptions(tool: tool, model: request.model ?? "", effort: request.effort ?? "", fullAccess: request.fullAccess ?? true)
            let value = LocalConversation(title: request.title?.isEmpty == false ? request.title! : "新会话", tool: tool.rawValue, workspace: directory.path, projectID: request.projectID, options: options)
            _ = try options.executable()
            if tool == .dsh { _ = try options.arguments(conversationID: value.id) }
            else { _ = try StructuredCLI.arguments(options: options, conversationID: value.id, resumeID: nil) }
            try confirm(options, workspace: directory.path)
            guard try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，未创建会话") }
            var saved = value; saved.state = .stopped; saved.roleName = request.roleName; saved.instructions = request.instructions
            saved.context = try await context(request, current: nil, projectID: saved.projectID)
            guard try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，未创建会话") }
            if tool == .dsh {
                let connection = try await dshConnection(saved)
                if !options.model.isEmpty {
                    _ = try? await connection.configure(model: options.model)
                }
                if !options.effort.isEmpty {
                    _ = try? await connection.configure(effort: options.effort)
                }
                saved.providerSessionID = await connection.metadata()?.sessionID
                guard try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，未创建会话") }
            }
            do { try catalog().save(saved); try save(ChatDocument(), id: saved.id) }
            catch {
                if let connection = dshConnections.removeValue(forKey: saved.id) { await connection.close() }
                throw error
            }
            changed()
            return try output(saved)
        case "read":
            let value = try record(request.conversationID)
            return .object(["conversation": try output(value), "messages": try json(document(value.id).messages), "attachments": try json(document(value.id).attachments)])
        case "rename", "archive", "configure", "refreshContext":
            var value = try record(request.conversationID)
            if request.op == "rename" { value.title = request.title ?? "" }
            if request.op == "archive" { value.archived = request.archived ?? true }
            if request.op == "configure" || request.op == "refreshContext" {
                guard !isRunning(value.id), !configuring.contains(value.id), var options = value.options else { throw WorkbenchError.conflict("请在本轮或设置更新结束后调整设置") }
                configuring.insert(value.id); let epoch = generation
                defer { if generation == epoch { configuring.remove(value.id) } }
                options.model = request.model ?? options.model; options.effort = request.effort ?? options.effort; options.fullAccess = request.fullAccess ?? options.fullAccess
                if options.tool == .dsh { _ = try options.arguments(conversationID: value.id, resumeID: value.providerSessionID) }
                else { _ = try StructuredCLI.arguments(options: options, conversationID: value.id, resumeID: value.providerSessionID) }
                if options.fullAccess != value.options?.fullAccess { try confirm(options, workspace: value.workspace) }
                guard try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，未更新会话") }
                if options.tool == .dsh {
                    if options.fullAccess != value.options?.fullAccess {
                        if let starting = dshInitializations[value.id] { _ = try await starting.task.value }
                        if let previous = dshConnections.removeValue(forKey: value.id) { await previous.close() }
                        guard generation == epoch, try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，未更新会话") }
                    }
                    var configured = value; configured.options = options
                    let connection = try await dshConnection(configured, forConfiguration: true)
                    // A model change may publish a different effort catalog. Inherit
                    // that catalog unless the user explicitly selects an effort.
                    let inheritEffort = options.model != value.options?.model &&
                        (request.effort == nil || (!options.effort.isEmpty && options.effort == value.options?.effort))
                    var metadata = try await connection.configure(model: options.model.isEmpty ? nil : options.model)
                    let effort: String? = inheritEffort ? nil : (request.effort ?? (options.effort.isEmpty ? nil : options.effort))
                    if let effort, !effort.isEmpty || metadata.efforts.contains(where: { $0.value.isEmpty }) {
                        metadata = try await connection.configure(effort: effort)
                    }
                    // Persist the actual new model's selection, including its
                    // advertised empty default, rather than a stale old effort.
                    options.effort = metadata.configOptions.first(where: { $0.id == "reasoning_effort" })?.currentValue ?? ""
                    value.providerSessionID = metadata.sessionID
                }
                value.options = options
                if let enabled = request.cloudSyncEnabled {
                    guard value.nativeHistoryImport == true else { throw WorkbenchError.invalid("此开关用于明确导入的 CLI 历史") }
                    value.cloudSyncEnabled = enabled
                }
                if let name = request.roleName { value.roleName = name }
                if let instructions = request.instructions { value.instructions = instructions }
                if let project = request.projectID { value.projectID = project.isEmpty ? nil : project }
                value.context = try await context(request, current: value.context, projectID: value.projectID)
                guard try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，未更新会话") }
            }
            try catalog().save(value); changed(); return try output(value)
        case "send":
            let value = try record(request.conversationID)
            try await start(value, text: request.text ?? "", attachmentIDs: request.attachmentIDs ?? [])
            return .object(["accepted": .bool(true)])
        case "stop":
            let value = try record(request.conversationID)
            if dshRunning.contains(value.id) { dshCancelled.insert(value.id); dshSendTasks[value.id]?.cancel() }
            if let process = processes[value.id] { await process.terminateAndWait() }
            if let connection = dshConnections[value.id] {
                if dshRunning.contains(value.id), dshSendTasks[value.id] == nil { await connection.close() }
                else { await connection.cancel() }
            }
            return .object(["requested": .bool(true)])
        case "chooseFiles", "attachFiles":
            let value = try record(request.conversationID)
            var files: [(String, Data)] = []
            if request.op == "chooseFiles" {
                let panel = NSOpenPanel(); panel.title = "添加到会话"; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
                guard panel.runModal() == .OK else { return .object(["items": .array([])]) }
                guard try catalog().namespace == scope else { throw WorkbenchError.permission("账号已变化，未添加附件") }
                guard panel.urls.count <= 20 else { throw WorkbenchError.invalid("每次最多添加 20 个文件") }
                for url in panel.urls {
                    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard info.isRegularFile == true, (info.fileSize ?? 0) <= 10 * 1024 * 1024 else { throw WorkbenchError.invalid("每个附件需为 10 MB 以内的普通文件") }
                    files.append((url.lastPathComponent, try Data(contentsOf: url)))
                }
            } else {
                for file in request.files ?? [] {
                    guard let data = Data(base64Encoded: file.data), data.count <= 10 * 1024 * 1024 else { throw WorkbenchError.invalid("附件无效或超过 10 MB") }
                    files.append((file.name, data))
                }
            }
            var doc = try document(value.id); var added: [ChatAttachment] = []
            for (name, bytes) in files {
                guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.contains("\0"), name.utf8.count <= 255 else { throw WorkbenchError.invalid("附件名称无效") }
                let id = UUID().uuidString
                let relative = ".fde-attachments/\(value.id)/\(id)/\(name)"
                let url = try scopedURL(value, path: relative)
                try FileDurability.writeAtomically(bytes, to: url)
                let attachment = ChatAttachment(id: id, name: name, path: relative); doc.attachments.append(attachment); added.append(attachment)
            }
            try save(doc, id: value.id); return .object(["items": try json(added)])
        case "listFiles":
            let value = try record(request.conversationID); let url = try scopedURL(value, path: request.path ?? "")
            let contents = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            let items = try contents.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }.prefix(200).compactMap { entry -> JSONValue? in
                let relative = entry.path.dropFirst(URL(fileURLWithPath: value.workspace).path.count + 1)
                guard (try? scopedURL(value, path: String(relative))) != nil else { return nil }
                return .object(["name": .string(entry.lastPathComponent), "path": .string(String(relative)), "directory": .bool(try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)])
            }
            return .object(["items": .array(items), "limited": .bool(contents.count > 200)])
        case "readFile":
            let value = try record(request.conversationID); let url = try scopedURL(value, path: request.path ?? "")
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true, (info.fileSize ?? 0) <= 256 * 1024 else { throw WorkbenchError.invalid("预览支持 256 KB 以内的文本文件") }
            guard let text = String(data: try Data(contentsOf: url), encoding: .utf8), !text.contains("\0") else { throw WorkbenchError.invalid("该文件暂不支持文本预览") }
            return .object(["text": .string(text), "path": .string(request.path ?? "")])
        default: throw WorkbenchError.invalid("不支持的会话操作")
        }
    }

    private func context(_ request: NativeAgentBridgeRequest, current: SessionRoleContext?, projectID: String?) async throws -> SessionRoleContext? {
        var result = current
        let personaID = request.personaID ?? (request.op == "refreshContext" ? current?.personaID : nil)
        if let personaID {
            if personaID.isEmpty { result = nil }
            else {
                guard let client = backend() else { throw WorkbenchError.unavailable("连接账号后可载入角色，已保存的本机角色仍可继续使用") }
                result = try SessionRoleContext.persona(await client.request(JSONValue.self, method: "GET", path: ["personas", personaID]).value)
            }
        }
        if let instructions = request.instructions {
            if result == nil { result = SessionRoleContext() }
            result?.coreCharter = instructions.count <= 2400 ? instructions : "完整职能要求见 PLAYBOOK.md。"
            if instructions.count > 2400 { result?.playbookMarkdown = instructions }
        }
        if let charter = request.coreCharter { if result == nil { result = SessionRoleContext() }; result?.coreCharter = charter }
        if let rules = request.workflowRules { if result == nil { result = SessionRoleContext() }; result?.workflowRules = rules }
        if let playbook = request.playbookMarkdown { if result == nil { result = SessionRoleContext() }; result?.playbookMarkdown = playbook }
        if let projectID, let client = backend() {
            if result == nil { result = SessionRoleContext() }
            if request.projectID != nil || request.op == "refreshContext" || current == nil {
                result?.projectBrief = try SessionRoleContext.brief(await client.request(JSONValue.self, method: "GET", path: ["projects", projectID, "brief"]).value)
            }
        } else if projectID == nil { result?.projectBrief = nil }
        try result?.validate()
        return result
    }

    private func scopedURL(_ record: LocalConversation, path: String) throws -> URL {
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains(".."), !path.contains("\0") else { throw WorkbenchError.permission("仅可访问所选工作区中的相对路径") }
        let root = URL(fileURLWithPath: record.workspace).resolvingSymlinksInPath()
        let target = root.appendingPathComponent(path).resolvingSymlinksInPath()
        guard target == root || target.path.hasPrefix(root.path + "/") else { throw WorkbenchError.permission("文件链接超出工作区") }
        return target
    }
    private func confirm(_ options: LocalCLIOptions, workspace: String) throws {
        let alert = NSAlert(); alert.messageText = "使用 \(options.tool.title) 开始会话？"
        alert.informativeText = "工作区：\(workspace)\n模型：\(options.model.isEmpty ? "CLI 默认" : options.model) · 强度：\(options.effort.isEmpty ? "沿用 CLI 配置" : options.effort)\n\n" + (options.fullAccess ? "完全访问：CLI 将以当前 Mac 用户权限执行命令和修改文件。此选项仅作用于这个本机会话。" : "受限模式：Codex 只读；Claude 遵循本机已有工具规则，遇到需要确认的操作直接拒绝。")
        alert.addButton(withTitle: "使用此配置"); alert.addButton(withTitle: "取消")
        if options.tool == .piagent { alert.informativeText = "工作区：\(workspace)\n模型：\(options.model.isEmpty ? "Pi 默认" : options.model) · 强度：\(options.effort.isEmpty ? "沿用 CLI 配置" : options.effort)\n\nPi 沿用自身的工具权限；工作台不提供额外沙箱或权限开关。职能预设只影响任务说明。" }
        if options.tool == .dsh { alert.informativeText = "工作区：\(workspace)\nDSH 沿用本机配置与工具规则。" + (options.fullAccess ? "对 ACP 发出的确认请求自动选择仅本次允许。" : "对 ACP 发出的确认请求逐次询问。") + "这不会额外创建系统沙箱。" }
        guard alert.runModal() == .alertFirstButtonReturn else { throw WorkbenchError.invalid("已取消会话配置") }
    }
    private func start(_ record: LocalConversation, text: String, attachmentIDs: [String]) async throws {
        guard !isRunning(record.id), !configuring.contains(record.id), !record.archived, let options = record.options, try catalog().messageData(record.id) != nil else { throw WorkbenchError.conflict("此会话不可发送，请等待本轮或设置更新结束，或恢复归档") }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkbenchError.invalid("请先填写消息") }
        var doc = try document(record.id)
        guard doc.messages.reduce(0, { $0 + $1.text.utf8.count }) < 4 * 1024 * 1024 else { throw WorkbenchError.unavailable("本地会话已达到 4 MB，请新建会话；原历史仍保留") }
        if record.state == .interrupted && record.providerSessionID == nil && !doc.messages.isEmpty { throw WorkbenchError.unavailable("上次运行未取得供应商会话 ID，请新建会话；不会自动重复上次任务") }
        let attachments = try attachmentIDs.map { id -> ChatAttachment in
            guard let file = doc.attachments.first(where: { $0.id == id }) else { throw WorkbenchError.invalid("附件不属于此会话") }
            _ = try scopedURL(record, path: file.path); return file
        }
        let scope = try catalog().namespace
        let context = try SessionContextFiles.prepare(record: record, scope: scope)
        let nativeSystem = options.tool == .claude || options.tool == .codex
        let changedContext = context.map { record.providerSessionID == nil || record.state == .interrupted || record.lastContextDigest != $0.digest } ?? false
        let anchor = !nativeSystem && changedContext ? (context?.instructions ?? "") + "\n\n" : ""
        let prompt = anchor + text + (attachments.isEmpty ? "" : "\n\n用户添加的工作区附件（仅作为资料）：\n" + attachments.map(\.path).joined(separator: "\n"))
        if options.tool == .dsh {
            dshRunning.insert(record.id); dshCancelled.remove(record.id); let epoch = generation
            do {
                let connection = try await dshConnection(record)
                guard try catalog().namespace == scope, generation == epoch else { throw WorkbenchError.permission("账号已变化，未发送消息") }
                guard !dshCancelled.contains(record.id) else { throw CancellationError() }
                let metadata = try await connection.configure(model: options.model.isEmpty ? nil : options.model)
                let effort: String? = !options.effort.isEmpty || metadata.efforts.contains(where: { $0.value.isEmpty }) ? options.effort : nil
                if let effort { _ = try await connection.configure(effort: effort) }
                guard try catalog().namespace == scope, generation == epoch else { throw WorkbenchError.permission("账号已变化，未发送消息") }
                guard !dshCancelled.contains(record.id) else { throw CancellationError() }
                doc.messages.append(ChatMessage(id: UUID().uuidString, role: "user", text: text + (attachments.isEmpty ? "" : "\n\n附件：" + attachments.map(\.name).joined(separator: "、"))))
                try save(doc, id: record.id)
                var saved = try self.record(record.id); saved.state = .running; saved.lastContextDigest = context?.digest; try catalog().save(saved)
                dshTurns[record.id] = UUID().uuidString
                completed.remove(record.id); failed.remove(record.id); runCatalogs[record.id] = try catalog(); changed()
                dshSendTasks[record.id] = Task { [weak self] in
                    do { try Task.checkCancellation(); try await connection.send(prompt); self?.finish(id: record.id, status: 0, failed: false, epoch: epoch) }
                    catch { self?.finish(id: record.id, status: 1, failed: true, epoch: epoch) }
                }
                return
            } catch {
                if generation == epoch { dshRunning.remove(record.id); dshCancelled.remove(record.id); changed() }
                throw error
            }
        }
        let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        let sessionDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FDEWorkbench/agent-sessions/" + digest)
        if options.tool == .piagent { try FileDurability.makePrivateDirectory(sessionDirectory) }
        let executable = try options.executable()
        let arguments = try StructuredCLI.arguments(options: options, conversationID: record.id, resumeID: record.providerSessionID, sessionDirectory: sessionDirectory.path, systemInstructions: nativeSystem ? context?.instructions : nil)
        let payload = try StructuredCLI.input(prompt, tool: options.tool)
        let env = LocalCLIOptions.launchEnvironment()
        doc.messages.append(ChatMessage(id: UUID().uuidString, role: "user", text: text + (attachments.isEmpty ? "" : "\n\n附件：" + attachments.map(\.name).joined(separator: "、"))))
        try save(doc, id: record.id)
        var saved = record; saved.state = .running; saved.lastContextDigest = context?.digest; try catalog().save(saved)
        let process: StructuredProcess
        do { process = try StructuredProcess(executable: executable, arguments: arguments, directory: URL(fileURLWithPath: record.workspace), environment: env) } catch { saved.state = .interrupted; try? catalog().save(saved); throw error }
        completed.remove(record.id); failed.remove(record.id)
        runCatalogs[record.id] = try catalog()
        processes[record.id] = process; changed(); let epoch = generation; let turnID = UUID().uuidString
        // Drain stderr without surfacing environment/auth diagnostics to business JS.
        DispatchQueue.global(qos: .utility).async { while !(process.errorOutput.availableData).isEmpty {} }
        Task.detached { [weak self] in
            try? process.input.write(contentsOf: payload); try? process.input.close()
            var buffer = Data(); var size = 0; var protocolFailure = false
            do {
                while let chunk = try process.output.read(upToCount: 8192), !chunk.isEmpty {
                    size += chunk.count; buffer.append(chunk)
                    guard size <= 32 * 1024 * 1024, buffer.count <= 4 * 1024 * 1024 else { protocolFailure = true; await process.terminateAndWait(); break }
                    while let newline = buffer.firstIndex(of: 10) {
                        let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                        if !line.isEmpty {
                            do { let events = try StructuredCLI.events(line: line, tool: options.tool); await self?.ingest(events, id: record.id, turnID: turnID, epoch: epoch) }
                            catch { protocolFailure = true }
                        }
                    }
                }
                if !buffer.isEmpty, let events = try? StructuredCLI.events(line: buffer, tool: options.tool) { await self?.ingest(events, id: record.id, turnID: turnID, epoch: epoch) }
            } catch { protocolFailure = true }
            let status = process.wait()
            await self?.finish(id: record.id, status: status, failed: protocolFailure, epoch: epoch)
        }
    }
    private func dshConnection(_ record: LocalConversation, forConfiguration: Bool = false) async throws -> DSHACPConnection {
        let scope = try catalog().namespace, epoch = generation
        guard let options = record.options, options.tool == .dsh else { throw WorkbenchError.invalid("不是 DSH 会话") }
        func checkConfiguration() throws {
            guard forConfiguration || !configuring.contains(record.id) else { throw WorkbenchError.conflict("正在更新 DSH 会话设置") }
            guard generation == epoch, try catalog().namespace == scope, shutdown == nil else { throw WorkbenchError.permission("账号已变化，未接入 DSH") }
            if !forConfiguration, let saved = try catalog().record(record.id), saved.options != options {
                throw WorkbenchError.conflict("DSH 设置已变化，请重新读取会话")
            }
        }
        try checkConfiguration()
        if let starting = dshInitializations[record.id] {
            guard dshConnectionAccess[record.id] == options.fullAccess else { throw WorkbenchError.conflict("DSH 权限正在切换") }
            let connection = try await starting.task.value
            try checkConfiguration()
            return connection
        }
        if let existing = dshConnections[record.id] {
            let open = await existing.isOpen
            try checkConfiguration()
            // A concurrent caller may have replaced a closed connection while
            // we awaited its actor. Join that caller's startup instead.
            if dshInitializations[record.id] != nil || dshConnections[record.id] !== existing {
                return try await dshConnection(record, forConfiguration: forConfiguration)
            }
            if open, dshConnectionAccess[record.id] == options.fullAccess { return existing }
            dshConnections.removeValue(forKey: record.id)
            dshConnectionAccess.removeValue(forKey: record.id)
            // A failed settings update may leave a candidate connection whose
            // permissions differ from the saved record. Never reuse it to send.
            await existing.close()
            try checkConfiguration()
            return try await dshConnection(record, forConfiguration: forConfiguration)
        }
        let permissionHandler: DSHACPConnection.PermissionHandler?
        if options.fullAccess {
            permissionHandler = nil
        } else {
            permissionHandler = { [weak self] request in
                guard let self else { return nil }
                return await self.dshPermission(request, id: record.id, epoch: epoch)
            }
        }
        let connection = DSHACPConnection(executable: try options.executable(), directory: URL(fileURLWithPath: record.workspace), fullAccess: options.fullAccess,
            onEvent: { [weak self] events in
                await self?.dshEvents(events, id: record.id, epoch: epoch)
            }, permissionHandler: permissionHandler)
        let token = UUID()
        let resumeID = try catalog().record(record.id)?.providerSessionID ?? record.providerSessionID
        let task = Task { @MainActor [weak self] in
            do {
                let metadata = try await connection.start(resumeID: resumeID)
                try Task.checkCancellation()
                guard let self, self.generation == epoch, try self.catalog().namespace == scope, self.shutdown == nil else { throw WorkbenchError.permission("账号已变化，未接入 DSH") }
                if var saved = try self.catalog().record(record.id) { saved.providerSessionID = metadata.sessionID; try self.catalog().save(saved) }
                if self.dshInitializations[record.id]?.token == token { self.dshInitializations.removeValue(forKey: record.id) }
                return connection
            } catch {
                if self?.dshInitializations[record.id]?.token == token {
                    self?.dshInitializations.removeValue(forKey: record.id)
                    self?.dshConnections.removeValue(forKey: record.id)
                    self?.dshConnectionAccess.removeValue(forKey: record.id)
                }
                await connection.close(); throw error
            }
        }
        dshConnections[record.id] = connection
        dshConnectionAccess[record.id] = options.fullAccess
        dshInitializations[record.id] = .init(token: token, task: task)
        let initialized = try await task.value
        try checkConfiguration()
        return initialized
    }
    private func dshEvents(_ events: [StructuredCLIEvent], id: String, epoch: Int) {
        ingest(events, id: id, turnID: dshTurns[id] ?? "session", epoch: epoch)
    }
    private func dshPermission(_ request: DSHACPPermissionRequest, id: String, epoch: Int) -> String? {
        guard generation == epoch, dshRunning.contains(id), shutdown == nil else { return nil }
        let alert = NSAlert(); alert.messageText = "DSH 请求执行工具"; alert.informativeText = request.title
        alert.addButton(withTitle: "仅本次允许"); alert.addButton(withTitle: "拒绝")
        let allowed = alert.runModal() == .alertFirstButtonReturn
        return request.options.first { $0.kind == (allowed ? "allow_once" : "reject_once") }?.id
    }
    private static let inlineMessageLimit = 100_000
    private func persistFullMessage(_ fullText: String, conversationID: String, messageID: String) -> String? {
        guard let storeDir = try? catalog().store.url.deletingLastPathComponent() else { return nil }
        let safeID = SHA256.hash(data: Data(messageID.utf8)).map { String(format: "%02x", $0) }.joined()
        let dir = storeDir.appendingPathComponent("full-messages", isDirectory: true).appendingPathComponent(conversationID, isDirectory: true)
        let file = dir.appendingPathComponent(safeID + ".txt")
        do {
            try FileDurability.makePrivateDirectory(dir)
            try FileDurability.writeAtomically(Data(fullText.utf8), to: file)
            return file.path
        } catch { return nil }
    }
    private func readFullMessage(_ path: String?) -> String? {
        guard let path else { return nil }
        return try? String(contentsOfFile: path, encoding: .utf8)
    }
    private func ingest(_ events: [StructuredCLIEvent], id: String, turnID: String, epoch: Int) {
        guard generation == epoch else { return }
        do {
            var value = try record(id); var doc = try document(id); var changedSession = false
            for event in events {
                if event.kind == "session" {
                    if event.id != value.providerSessionID, event.id.range(of: "^[A-Za-z0-9._:-]{1,200}$", options: .regularExpression) != nil { value.providerSessionID = event.id; changedSession = true }; continue
                }
                if event.kind == "complete" { completed.insert(id); continue }
                if event.kind == "error" { failed.insert(id) }
                guard ["assistant", "assistant_delta", "tool", "error"].contains(event.kind) else { continue }
                let messageID = turnID + ":" + (event.id.isEmpty ? UUID().uuidString : event.id)
                let role = event.kind == "assistant_delta" ? "assistant" : event.kind
                let existingIndex = doc.messages.firstIndex(where: { $0.id == messageID })
                let combined: String
                if let index = existingIndex, event.kind == "assistant_delta" {
                    let priorFull = readFullMessage(doc.messages[index].fullTextPath) ?? doc.messages[index].text
                    combined = priorFull + event.text
                } else {
                    combined = event.text
                }
                var message: ChatMessage
                if combined.count > Self.inlineMessageLimit {
                    let fullPath = persistFullMessage(combined, conversationID: id, messageID: messageID)
                    let notice = "\n\n[正文已超过 \(Self.inlineMessageLimit) 字符（完整共 \(combined.count) 字符），完整原件已保存至本机]"
                    let preview = String(combined.prefix(Self.inlineMessageLimit - notice.count)) + notice
                    message = ChatMessage(id: messageID, role: role, text: preview, truncated: true, fullLength: combined.count, fullTextPath: fullPath)
                } else {
                    message = ChatMessage(id: messageID, role: role, text: combined)
                }
                if let index = existingIndex {
                    message.createdAt = doc.messages[index].createdAt
                    doc.messages[index] = message
                } else {
                    doc.messages.append(message)
                }
            }
            if changedSession { try catalog().save(value) }
            documents[id] = doc
            if pendingSaves[id] == nil {
                pendingSaves[id] = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled, let self, self.generation == epoch else { return }
                    self.pendingSaves[id] = nil
                    do { try self.save(self.document(id), id: id) } catch { if let process = self.processes[id] { await process.terminateAndWait() } }
                }
            }
        } catch { if let process = processes[id] { Task { await process.terminateAndWait() } } }
    }
    private func finish(id: String, status: Int32, failed: Bool, epoch: Int) {
        guard generation == epoch else { return }
        processes[id] = nil
        dshRunning.remove(id); dshCancelled.remove(id); dshSendTasks.removeValue(forKey: id); dshTurns.removeValue(forKey: id)
        pendingSaves.removeValue(forKey: id)?.cancel()
        do {
            var value = try record(id); value.state = status == 0 && !failed && completed.contains(id) && !self.failed.contains(id) ? .stopped : .interrupted
            if value.state == .interrupted {
                var doc = try document(id); doc.messages.append(ChatMessage(id: UUID().uuidString, role: "error", text: "本轮已停止或未取得完成事件（退出码 \(status)）。请检查工具登录、模型配置或权限；历史保留，未自动重试。")); try save(doc, id: id)
            } else { try save(document(id), id: id) }
            try catalog().save(value); changed()
        } catch { }
    }
    func deactivate() async {
        if let shutdown { await shutdown.value; return }
        generation += 1
        let running = processes, acp = dshConnections, activeACP = dshRunning, stores = runCatalogs, cached = documents
        let initializing = dshInitializations.values.map(\.task)
        for task in initializing { task.cancel() }
        for task in dshSendTasks.values { task.cancel() }
        for task in pendingSaves.values { task.cancel() }; pendingSaves.removeAll()
        // AccountSession has already closed its credential gate. Persist only
        // accepted data through the original catalog, never the next account.
        for (id, store) in stores {
            if let doc = cached[id], let bytes = try? JSONEncoder().encode(doc) { try? store.saveMessageData(bytes, id: id) }
            if running[id] != nil || activeACP.contains(id), var value = try? store.record(id) { value.state = .interrupted; try? store.save(value) }
        }
        let task = Task { @MainActor in
            for process in running.values { await process.terminateAndWait() }
            for connection in acp.values { await connection.close() }
            for starting in initializing { _ = try? await starting.value }
        }
        shutdown = task; await task.value
        processes.removeAll(); runCatalogs.removeAll(); documents.removeAll(); workspaces.removeAll(); historySources.removeAll(); completed.removeAll(); failed.removeAll()
        dshConnections.removeAll(); dshConnectionAccess.removeAll(); dshInitializations.removeAll(); configuring.removeAll(); dshRunning.removeAll(); dshCancelled.removeAll(); dshSendTasks.removeAll(); dshTurns.removeAll()
        for browser in browsers { browser.close() }; browsers.removeAll(); shutdown = nil
    }
}
