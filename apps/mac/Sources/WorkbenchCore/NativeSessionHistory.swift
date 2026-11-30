import Darwin
import Foundation

public struct NativeSessionSource: Codable, Equatable, Sendable {
    public let tool: LocalCLITool
    public let sessionID: String
    public let workspace: String
    public let title: String
    public let updatedAt: Date?
    public init(tool: LocalCLITool, sessionID: String, workspace: String, title: String, updatedAt: Date? = nil) {
        self.tool = tool; self.sessionID = sessionID; self.workspace = workspace; self.title = title; self.updatedAt = updatedAt
    }
}

public struct NativeSessionHistoryPage: Codable, Equatable, Sendable {
    public let items: [NativeSessionSource]
    public let nextCursor: String?
    public let notice: String?
}

public struct NativeSessionMessage: Codable, Equatable, Sendable {
    public let id: String
    public let role: String
    public let text: String
    public let createdAt: Date?
}

public struct NativeSessionRead: Codable, Equatable, Sendable {
    public let source: NativeSessionSource
    public let messages: [NativeSessionMessage]
    public let complete: Bool
    public let notice: String?
}

/// Explicit local browsing only. This service never resumes, imports, or synchronizes a session.
public struct NativeSessionHistory: Sendable {
    static let byteLimit = 4 * 1024 * 1024
    private let claudeRoot: URL
    private let codexExecutable: URL?
    private let timeout: TimeInterval

    public init(claudeConfigDirectory: URL? = nil) {
        let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap { value in
            value.isEmpty ? nil : URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
        }
        claudeRoot = claudeConfigDirectory ?? configured ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        codexExecutable = nil; timeout = 8
    }

    // An injected executable is confined to native synthetic protocol tests, not a web argument.
    init(claudeConfigDirectory: URL, codexExecutable: URL, timeout: TimeInterval = 8) {
        claudeRoot = claudeConfigDirectory; self.codexExecutable = codexExecutable
        self.timeout = min(15, max(0.05, timeout))
    }

    public func list(tool: LocalCLITool, workspace: URL, cursor: String? = nil, limit: Int = 50) async throws -> NativeSessionHistoryPage {
        let directory = try HistoryBoundary.workspace(workspace)
        guard (1...100).contains(limit) else { throw WorkbenchError.invalid("历史列表每页须为 1–100 项") }
        let token = try HistoryCursor.decode(cursor, tool: tool, workspace: directory.path)
        switch tool {
        case .claude:
            return try await Task.detached(priority: .utility) {
                try ClaudeHistory(root: claudeRoot, workspace: directory, timeout: timeout).list(after: token, limit: limit)
            }.value
        case .codex:
            let executable = try codexExecutable ?? LocalCLIOptions(tool: .codex).executable()
            return try await CodexHistoryRPC.run(executable: executable, workspace: directory, timeout: timeout) { rpc in
                var params: [String: JSONValue] = ["cwd": .string(directory.path), "limit": .integer(Int64(limit)),
                    "modelProviders": .array([]), "sourceKinds": .array(["cli", "vscode", "exec", "appServer"].map(JSONValue.string)),
                    "sortKey": .string("updated_at"), "sortDirection": .string("desc"), "useStateDbOnly": .bool(true)]
                if let token { params["cursor"] = .string(token) }
                let result = try rpc.request("thread/list", params)
                guard let rows = result.object?["data"]?.array, rows.count <= limit else { throw HistoryBoundary.protocolError }
                let sources = try rows.map { try CodexHistory.source($0, workspace: directory.path) }
                let next = try HistoryBoundary.nextCursor(result)
                if next == token, next != nil { throw HistoryBoundary.protocolError }
                return NativeSessionHistoryPage(items: sources, nextCursor: try HistoryCursor.encode(next, tool: tool, workspace: directory.path),
                    notice: "仅列出此工作区已索引、未归档的主会话；不会扫描修复 Codex 历史索引。")
            }
        default: throw WorkbenchError.unavailable("此工具尚未提供历史会话读取适配")
        }
    }

    public func read(source: NativeSessionSource) async throws -> NativeSessionRead {
        try HistoryBoundary.sessionID(source.sessionID)
        let directory = try HistoryBoundary.workspace(URL(fileURLWithPath: source.workspace))
        guard directory.path == source.workspace else { throw WorkbenchError.permission("会话工作区必须使用真实路径") }
        switch source.tool {
        case .claude:
            return try await Task.detached(priority: .utility) {
                try ClaudeHistory(root: claudeRoot, workspace: directory, timeout: timeout).read(source)
            }.value
        case .codex:
            let executable = try codexExecutable ?? LocalCLIOptions(tool: .codex).executable()
            return try await CodexHistoryRPC.run(executable: executable, workspace: directory, timeout: timeout) { rpc in
                try CodexHistory.read(source, rpc: rpc)
            }
        default: throw WorkbenchError.unavailable("此工具尚未提供历史会话读取适配")
        }
    }
}

private enum HistoryBoundary {
    static let protocolError = WorkbenchError.invalid("历史会话协议返回了无法验证的数据")
    static let limitError = WorkbenchError.unavailable("历史读取超过 4 MiB 或请求数量上限；未返回截断的完整会话")

    static func workspace(_ url: URL) throws -> URL {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0") else { throw WorkbenchError.invalid("工作区路径无效") }
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &directory), directory.boolValue else {
            throw WorkbenchError.unavailable("历史会话的工作区已不存在，请先重新选择工作区")
        }
        return canonical
    }

    static func matches(_ raw: String?, workspace: String) -> Bool {
        guard let raw, raw.hasPrefix("/"), !raw.contains("\0") else { return false }
        return URL(fileURLWithPath: raw).standardizedFileURL.resolvingSymlinksInPath().path == workspace
    }

    static func sessionID(_ id: String) throws {
        guard id.range(of: "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", options: .regularExpression) != nil,
              UUID(uuidString: id) != nil else { throw WorkbenchError.invalid("原生会话 ID 必须为 UUID") }
    }

    static func nextCursor(_ value: JSONValue) throws -> String? {
        guard let cursor = value.object?["nextCursor"], cursor != .null else { return nil }
        guard let text = cursor.string, !text.isEmpty, text.utf8.count <= 2048 else { throw protocolError }
        return text
    }

    static func date(_ value: JSONValue?) -> Date? {
        if let seconds = value?.integer { return Date(timeIntervalSince1970: TimeInterval(seconds)) }
        if case .number(let seconds) = value { return seconds.isFinite ? Date(timeIntervalSince1970: seconds) : nil }
        guard let text = value?.string else { return nil }
        let format = ISO8601DateFormatter(); format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let result = format.date(from: text) { return result }
        format.formatOptions = [.withInternetDateTime]; return format.date(from: text)
    }

    static func title(_ value: String?, fallback: String) -> String {
        let title = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? fallback : String(title.prefix(200))
    }

    static func bounded(_ value: NativeSessionRead) throws -> NativeSessionRead {
        guard try JSONEncoder().encode(value).count <= NativeSessionHistory.byteLimit else { throw limitError }
        return value
    }
}

private struct HistoryCursor: Codable {
    let version: Int
    let tool: LocalCLITool
    let workspace: String
    let token: String
    static func decode(_ cursor: String?, tool: LocalCLITool, workspace: String) throws -> String? {
        guard let cursor else { return nil }
        guard cursor.utf8.count <= 8192, let bytes = Data(base64Encoded: cursor),
              let value = try? JSONDecoder().decode(Self.self, from: bytes), value.version == 1,
              value.tool == tool, value.workspace == workspace, !value.token.isEmpty, value.token.utf8.count <= 2048 else {
            throw WorkbenchError.invalid("历史分页游标与工具或工作区不匹配")
        }
        return value.token
    }
    static func encode(_ token: String?, tool: LocalCLITool, workspace: String) throws -> String? {
        guard let token else { return nil }
        return try JSONEncoder().encode(Self(version: 1, tool: tool, workspace: workspace, token: token)).base64EncodedString()
    }
}

/// A small, operation-scoped client with a fixed read-only method allowlist.
private final class CodexHistoryRPC {
    private let process: StructuredProcess
    private let budget: HistoryReadBudget
    private var pending = Data()
    private var requestID: Int64 = 0
    private init(process: StructuredProcess, budget: HistoryReadBudget) { self.process = process; self.budget = budget }

    static func run<T: Sendable>(executable: URL, workspace: URL, timeout: TimeInterval,
                                operation: @escaping @Sendable (CodexHistoryRPC) throws -> T) async throws -> T {
        let process = try StructuredProcess(executable: executable, arguments: ["app-server"], directory: workspace, environment: LocalCLIOptions.launchEnvironment())
        let budget = HistoryReadBudget(timeout: timeout)
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled { await process.terminateAndWait() }
        }
        defer { timer.cancel() }
        DispatchQueue.global(qos: .utility).async {
            while true {
                let bytes = process.errorOutput.availableData
                if bytes.isEmpty { return }
                do { try budget.consume(bytes.count) }
                catch { Task { await process.terminateAndWait() }; return }
            }
        }
        return try await withTaskCancellationHandler(operation: {
            do {
                let result = try await Task.detached(priority: .utility) {
                    let rpc = CodexHistoryRPC(process: process, budget: budget)
                    _ = try rpc.request("initialize", ["clientInfo": .object(["name": .string("fde-workbench-history"), "version": .string("1")]),
                        "capabilities": .object(["experimentalApi": .bool(false)])])
                    try rpc.send(.object(["method": .string("initialized"), "params": .object([:])]))
                    return try operation(rpc)
                }.value
                await process.terminateAndWait()
                try Task.checkCancellation()
                return result
            } catch { await process.terminateAndWait(); throw error }
        }, onCancel: { process.stop() })
    }

    private func send(_ value: JSONValue) throws {
        try budget.consume(0)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(value)
        guard bytes.count <= 16 * 1024 else { throw HistoryBoundary.limitError }
        try process.input.write(contentsOf: bytes + Data([10]))
    }

    func request(_ method: String, _ params: [String: JSONValue]) throws -> JSONValue {
        guard ["initialize", "thread/list", "thread/read", "thread/turns/list", "thread/items/list"].contains(method), requestID < 64 else {
            throw HistoryBoundary.limitError
        }
        requestID += 1
        try send(.object(["id": .integer(requestID), "method": .string(method), "params": .object(params)]))
        while true {
            try budget.consume(0)
            while let newline = pending.firstIndex(of: 10) {
                let line = Data(pending[..<newline]); pending.removeSubrange(...newline)
                if line.isEmpty { continue }
                guard let event = try? JSONDecoder().decode(JSONValue.self, from: line), let row = event.object else { throw HistoryBoundary.protocolError }
                // Reject before testing response IDs: a server request can reuse our ID.
                if row["method"] != nil, row["id"] != nil { throw WorkbenchError.permission("历史读取拒绝 CLI 工具或审批请求") }
                if row["id"] == nil, row["method"] != nil { continue }
                guard row["id"]?.integer == requestID else { throw HistoryBoundary.protocolError }
                guard row["error"] == nil, let result = row["result"], result.object != nil else {
                    throw WorkbenchError.unavailable("Codex 未提供所需历史读取协议，请检查 CLI 版本")
                }
                return result
            }
            let bytes = process.output.availableData
            try budget.consume(bytes.count)
            guard !bytes.isEmpty else { throw WorkbenchError.unavailable("Codex 历史读取中断或超时") }
            pending.append(bytes)
        }
    }
}

private final class HistoryReadBudget: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = 0
    private let deadline: TimeInterval
    init(timeout: TimeInterval) { deadline = ProcessInfo.processInfo.systemUptime + timeout }
    func consume(_ count: Int) throws {
        lock.lock(); defer { lock.unlock() }
        bytes += count
        guard bytes <= NativeSessionHistory.byteLimit else { throw HistoryBoundary.limitError }
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw WorkbenchError.unavailable("历史读取超时") }
    }
}

private enum CodexHistory {
    static func source(_ value: JSONValue, workspace: String, expectedID: String? = nil) throws -> NativeSessionSource {
        guard let row = value.object, let id = row["id"]?.string else { throw HistoryBoundary.protocolError }
        try HistoryBoundary.sessionID(id)
        guard expectedID == nil || id == expectedID, HistoryBoundary.matches(row["cwd"]?.string, workspace: workspace) else {
            throw WorkbenchError.permission("Codex 会话 ID 或工作区与请求不符")
        }
        return NativeSessionSource(tool: .codex, sessionID: id, workspace: workspace,
            title: HistoryBoundary.title(row["name"]?.string ?? row["preview"]?.string, fallback: id), updatedAt: HistoryBoundary.date(row["updatedAt"]))
    }

    static func read(_ requested: NativeSessionSource, rpc: CodexHistoryRPC) throws -> NativeSessionRead {
        let info = try rpc.request("thread/read", ["threadId": .string(requested.sessionID), "includeTurns": .bool(false)])
        guard let thread = info.object?["thread"] else { throw HistoryBoundary.protocolError }
        let verified = try source(thread, workspace: requested.workspace, expectedID: requested.sessionID)
        let mode = thread.object?["historyMode"]?.string ?? "legacy"
        guard ["legacy", "paginated"].contains(mode) else { throw WorkbenchError.unavailable("Codex 历史存储格式尚不受支持") }
        var messages: [NativeSessionMessage] = [], seen: [String: NativeSessionMessage] = [:]
        var complete = thread.object?["status"]?.object?["type"]?.string != "active"
        var cursor: String?, cursors: Set<String> = [], turns: Set<String> = []
        repeat {
            var params: [String: JSONValue] = ["threadId": .string(requested.sessionID), "limit": .integer(10),
                "sortDirection": .string("asc"), "itemsView": .string(mode == "paginated" ? "notLoaded" : "full")]
            if let cursor { params["cursor"] = .string(cursor) }
            let page = try rpc.request("thread/turns/list", params)
            guard let rows = page.object?["data"]?.array, rows.count <= 10 else { throw HistoryBoundary.protocolError }
            for turn in rows {
                guard let row = turn.object, let turnID = row["id"]?.string, !turnID.isEmpty, turnID.utf8.count <= 200,
                      turns.insert(turnID).inserted else { throw HistoryBoundary.protocolError }
                guard let status = row["status"]?.string, ["completed", "interrupted", "failed", "inProgress"].contains(status) else { throw HistoryBoundary.protocolError }
                if status == "inProgress" { complete = false }
                let date = HistoryBoundary.date(row["startedAt"])
                if mode == "paginated" {
                    var itemCursor: String?, itemCursors: Set<String> = []
                    repeat {
                        var itemParams: [String: JSONValue] = ["threadId": .string(requested.sessionID), "turnId": .string(turnID), "limit": .integer(50), "sortDirection": .string("asc")]
                        if let itemCursor { itemParams["cursor"] = .string(itemCursor) }
                        let items = try rpc.request("thread/items/list", itemParams)
                        guard let entries = items.object?["data"]?.array, entries.count <= 50 else { throw HistoryBoundary.protocolError }
                        for entry in entries {
                            guard entry.object?["turnId"]?.string == turnID, let item = entry.object?["item"] else { throw HistoryBoundary.protocolError }
                            try append(item, date: date, messages: &messages, seen: &seen, complete: &complete)
                        }
                        itemCursor = try HistoryBoundary.nextCursor(items)
                        if let itemCursor, !itemCursors.insert(itemCursor).inserted { throw HistoryBoundary.protocolError }
                    } while itemCursor != nil
                } else {
                    guard row["itemsView"] == nil || row["itemsView"]?.string == "full", let items = row["items"]?.array else { throw HistoryBoundary.protocolError }
                    for item in items { try append(item, date: date, messages: &messages, seen: &seen, complete: &complete) }
                }
            }
            cursor = try HistoryBoundary.nextCursor(page)
            if let cursor, !cursors.insert(cursor).inserted { throw HistoryBoundary.protocolError }
        } while cursor != nil
        let ending = try rpc.request("thread/read", ["threadId": .string(requested.sessionID), "includeTurns": .bool(false)])
        guard let endingThread = ending.object?["thread"] else { throw HistoryBoundary.protocolError }
        let latest = try source(endingThread, workspace: requested.workspace, expectedID: requested.sessionID)
        if latest.updatedAt != verified.updatedAt || endingThread.object?["status"]?.object?["type"]?.string == "active" { complete = false }
        return try HistoryBoundary.bounded(NativeSessionRead(source: latest, messages: messages, complete: complete,
            notice: complete ? nil : "会话仍在变化或包含尚不支持的内容；当前结果不是完整历史。"))
    }

    private static func append(_ value: JSONValue, date: Date?, messages: inout [NativeSessionMessage],
                               seen: inout [String: NativeSessionMessage], complete: inout Bool) throws {
        guard let row = value.object, let id = row["id"]?.string, !id.isEmpty, id.utf8.count <= 512, let type = row["type"]?.string else { throw HistoryBoundary.protocolError }
        var role: String, text: String
        switch type {
        case "userMessage":
            role = "user"
            guard let content = row["content"]?.array else { throw HistoryBoundary.protocolError }
            var pieces: [String] = []
            for block in content {
                if block.object?["type"]?.string == "text", let value = block.object?["text"]?.string { pieces.append(value) }
                else { complete = false }
            }
            text = pieces.joined(separator: "\n")
        case "agentMessage", "plan":
            role = "assistant"; guard let value = row["text"]?.string else { throw HistoryBoundary.protocolError }; text = value
            if !(row["questions"]?.array ?? []).isEmpty { complete = false }
        case "commandExecution":
            role = "tool"; text = [row["command"]?.string, row["status"]?.string, row["aggregatedOutput"]?.string].compactMap { $0 }.joined(separator: "\n")
        case "fileChange", "mcpToolCall", "dynamicToolCall", "webSearch", "functionCallOutput", "collabAgentToolCall", "subAgentActivity":
            role = "tool"
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            text = String(decoding: try encoder.encode(value), as: UTF8.self)
        case "reasoning": return // Deliberation is deliberately outside the visible transcript contract.
        default: complete = false; return
        }
        let message = NativeSessionMessage(id: id, role: role, text: text, createdAt: date)
        if let previous = seen[id] { guard previous == message else { throw WorkbenchError.conflict("读取期间 Codex 消息发生变化") }; return }
        seen[id] = message; messages.append(message)
        guard messages.count <= 10_000 else { throw HistoryBoundary.limitError }
    }
}

/// Isolated compatibility reader for Claude's internal JSONL format, not a public CLI protocol.
private struct ClaudeHistory {
    let root: URL
    let workspace: URL
    let timeout: TimeInterval
    private static let liteLimit = 64 * 1024

    private func bucket() throws -> URL {
        guard root.isFileURL, root.path.hasPrefix("/"), !root.path.contains("\0") else { throw WorkbenchError.invalid("Claude 历史根目录无效") }
        let encoded = workspace.path.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
        guard encoded.utf8.count <= 200 else { throw WorkbenchError.unavailable("此 Claude 工作区使用版本相关的长路径哈希目录，当前只读适配尚不支持") }
        let projects = root.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent("projects")
        let candidate = projects.appendingPathComponent(encoded)
        guard candidate.resolvingSymlinksInPath().path == candidate.path, projects.resolvingSymlinksInPath().path == projects.path else {
            throw WorkbenchError.permission("Claude 历史目录不能链接至其他位置")
        }
        return candidate
    }

    func list(after: String?, limit: Int) throws -> NativeSessionHistoryPage {
        let directory = try bucket(), budget = HistoryReadBudget(timeout: timeout)
        if let after { try HistoryBoundary.sessionID(after) }
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return NativeSessionHistoryPage(items: [], nextCursor: nil, notice: "此工作区未找到标准 Claude 会话目录；不自动合并 worktree 或自定义项目目录。")
        }
        guard let enumeration = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]) else {
            throw WorkbenchError.unavailable("无法列出 Claude 历史目录")
        }
        var ids: [String] = [], count = 0
        for case let file as URL in enumeration {
            try budget.consume(0); count += 1
            guard count <= 2000 else { throw WorkbenchError.unavailable("Claude 工作区目录超过 2000 项，无法有界列出历史") }
            guard file.pathExtension == "jsonl" else { continue }
            let id = file.deletingPathExtension().lastPathComponent
            if (try? HistoryBoundary.sessionID(id)) != nil { ids.append(id) }
        }
        ids.sort()
        var items: [NativeSessionSource] = [], last: String?, incomplete = false, scanned = 0
        let candidates = ids.filter { after == nil || $0 > after! }
        for id in candidates {
            if items.count == limit || scanned == 24 { break }
            scanned += 1; last = id
            do {
                let file = try HistoryFile(directory.appendingPathComponent(id + ".jsonl"))
                let data = try file.lite(maximum: Self.liteLimit, budget: budget)
                let entries = try parse(data, budget: budget).entries
                try verify(entries, id: id, budget: budget)
                guard entries.first(where: { $0["type"]?.string == "user" })?["isSidechain"] != .bool(true) else { incomplete = true; continue }
                items.append(source(id: id, entries: entries, modified: file.modified))
            } catch let error as WorkbenchError {
                if case .unavailable = error { throw error }
                incomplete = true
            } catch { incomplete = true }
        }
        let hasMore = last.map { last in candidates.contains { $0 > last } } ?? false
        let next = try HistoryCursor.encode(hasMore ? last : nil, tool: .claude, workspace: workspace.path)
        return NativeSessionHistoryPage(items: items, nextCursor: next,
            notice: incomplete ? "部分 Claude 文件无法验证工作区或格式，已跳过；使用内部 JSONL 格式适配。" : "使用 Claude 内部 JSONL 格式适配；仅当前工作区，按会话 ID 分页。")
    }

    func read(_ requested: NativeSessionSource) throws -> NativeSessionRead {
        let file = try HistoryFile(try bucket().appendingPathComponent(requested.sessionID + ".jsonl"))
        let budget = HistoryReadBudget(timeout: timeout)
        let data = try file.full(budget: budget)
        let parsed = try parse(data, budget: budget)
        try verify(parsed.entries, id: requested.sessionID, budget: budget)
        var complete = parsed.complete && file.unchanged
        let chain = try ClaudeChain.build(parsed.entries, budget: budget, complete: &complete)
        var messages: [NativeSessionMessage] = []
        for entry in chain {
            try budget.consume(0)
            guard ClaudeChain.visible(entry) else { continue }
            guard let id = entry["uuid"]?.string, let role = entry["type"]?.string,
                  let message = entry["message"]?.object else { complete = false; continue }
            let date = HistoryBoundary.date(entry["timestamp"])
            if let text = message["content"]?.string {
                messages.append(.init(id: id, role: role, text: text, createdAt: date))
            } else if let blocks = message["content"]?.array {
                for (index, value) in blocks.enumerated() {
                    guard let block = value.object, let type = block["type"]?.string else { complete = false; continue }
                    var text: String, projectedRole = role
                    switch type {
                    case "text": guard let value = block["text"]?.string else { complete = false; continue }; text = value
                    case "tool_use":
                        projectedRole = "tool"
                        guard let name = block["name"]?.string else { complete = false; continue }
                        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                        let input = try encoder.encode(block["input"] ?? .null)
                        text = name + "\n" + String(decoding: input, as: UTF8.self)
                    case "tool_result":
                        projectedRole = "tool"
                        if let value = block["content"]?.string { text = value }
                        else if let content = block["content"]?.array {
                            var pieces: [String] = []
                            for value in content {
                                if value.object?["type"]?.string == "text", let value = value.object?["text"]?.string { pieces.append(value) }
                                else { complete = false }
                            }
                            text = pieces.joined(separator: "\n")
                        } else { complete = false; continue }
                        if block["is_error"] == .bool(true) { text = "工具错误\n" + text }
                    case "thinking", "redacted_thinking": continue
                    default: complete = false; continue
                    }
                    messages.append(.init(id: "\(id):\(index)", role: projectedRole, text: text, createdAt: date))
                }
            } else { complete = false }
            guard messages.count <= 10_000 else { throw HistoryBoundary.limitError }
        }
        if !file.unchanged { complete = false }
        let verified = source(id: requested.sessionID, entries: parsed.entries, modified: file.modified)
        return try HistoryBoundary.bounded(NativeSessionRead(source: verified, messages: messages, complete: complete,
            notice: complete ? "Claude 内部格式适配：返回当前可见主链，压缩摘要替代更早上下文，不包含子代理会话。" : "Claude 文件仍在变化、含不支持的内容或主链不完整；当前结果不是完整历史。"))
    }

    private func verify(_ entries: [[String: JSONValue]], id: String, budget: HistoryReadBudget) throws {
        var verified = false
        var checked: Set<String> = []
        for row in entries {
            try budget.consume(0)
            if let sessionID = row["sessionId"]?.string, sessionID != id { throw WorkbenchError.permission("Claude 文件会话 ID 与请求不符") }
            if let cwd = row["cwd"]?.string, checked.insert(cwd).inserted {
                guard HistoryBoundary.matches(cwd, workspace: workspace.path) else { throw WorkbenchError.permission("Claude 会话属于其他工作区") }
                verified = true
            }
        }
        guard verified else { throw WorkbenchError.permission("无法从 Claude 记录验证工作区归属") }
    }

    private func source(id: String, entries: [[String: JSONValue]], modified: Date?) -> NativeSessionSource {
        let title = entries.reversed().compactMap { $0["customTitle"]?.string }.first
            ?? entries.reversed().compactMap { $0["aiTitle"]?.string }.first
            ?? entries.reversed().compactMap { $0["summary"]?.string }.first
        let first = entries.first { ClaudeChain.visible($0) && $0["type"]?.string == "user" }
        let content = first?["message"]?.object?["content"]
        let prompt = content?.string ?? content?.array?.first { $0.object?["type"]?.string == "text" }?.object?["text"]?.string
        return .init(tool: .claude, sessionID: id, workspace: workspace.path, title: HistoryBoundary.title(title ?? prompt, fallback: id), updatedAt: modified)
    }

    private func parse(_ data: Data, budget: HistoryReadBudget) throws -> (entries: [[String: JSONValue]], complete: Bool) {
        var entries: [[String: JSONValue]] = [], complete = true
        var count = 0
        for line in data.split(separator: 10) {
            try budget.consume(0); count += 1
            guard count <= 10_000 else { throw HistoryBoundary.limitError }
            guard !line.allSatisfy({ $0 == 13 || $0 == 32 || $0 == 9 }) else { continue }
            if let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line)), let row = value.object {
                entries.append(row)
                if row["message"] != nil, !["user", "assistant", "progress", "system", "attachment"].contains(row["type"]?.string ?? "") { complete = false }
            }
            else { complete = false }
        }
        return (entries, complete)
    }
}

private final class HistoryFile {
    private let handle: FileHandle
    private let initial: stat
    var modified: Date? { Date(timeIntervalSince1970: TimeInterval(initial.st_mtimespec.tv_sec) + Double(initial.st_mtimespec.tv_nsec) / 1_000_000_000) }
    var unchanged: Bool {
        var current = stat()
        return fstat(handle.fileDescriptor, &current) == 0 && current.st_size == initial.st_size &&
            current.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec && current.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec
    }
    init(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw WorkbenchError.permission("无法安全打开 Claude 历史文件") }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
            Darwin.close(descriptor); throw WorkbenchError.permission("Claude 历史必须是普通文件")
        }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true); initial = info
    }
    func full(budget: HistoryReadBudget) throws -> Data {
        guard initial.st_size <= Int64(NativeSessionHistory.byteLimit) else { throw HistoryBoundary.limitError }
        var result = Data()
        while true {
            try budget.consume(0)
            let bytes = try handle.read(upToCount: min(64 * 1024, NativeSessionHistory.byteLimit - result.count + 1)) ?? Data()
            try budget.consume(bytes.count)
            if bytes.isEmpty { return result }
            result.append(bytes)
        }
    }
    func lite(maximum: Int, budget: HistoryReadBudget) throws -> Data {
        let head = try handle.read(upToCount: maximum) ?? Data(); try budget.consume(head.count)
        if initial.st_size <= Int64(maximum) { return head }
        var result = head.lastIndex(of: 10).map { Data(head[...$0]) } ?? Data()
        let tailOffset = max(Int64(maximum), initial.st_size - Int64(maximum))
        try handle.seek(toOffset: UInt64(tailOffset))
        let tail = try handle.read(upToCount: maximum) ?? Data(); try budget.consume(tail.count)
        if let newline = tail.firstIndex(of: 10) { result.append(tail[tail.index(after: newline)...]) }
        return result
    }
}

private enum ClaudeChain {
    static func visible(_ row: [String: JSONValue]) -> Bool {
        ["user", "assistant"].contains(row["type"]?.string ?? "") && row["isMeta"] != .bool(true) && row["isSidechain"] != .bool(true) && (row["teamName"]?.string?.isEmpty ?? true)
    }
    static func build(_ all: [[String: JSONValue]], budget: HistoryReadBudget, complete: inout Bool) throws -> [[String: JSONValue]] {
        let types = ["user", "assistant", "progress", "system", "attachment"]
        var byID: [String: [String: JSONValue]] = [:], lastPosition: [String: Int] = [:]
        for (position, row) in all.enumerated() where types.contains(row["type"]?.string ?? "") {
            guard let id = row["uuid"]?.string, !id.isEmpty, id.utf8.count <= 512 else { complete = false; continue }
            byID[id] = row; lastPosition[id] = position
        }
        let ids = byID.keys.sorted { lastPosition[$0]! < lastPosition[$1]! }
        let entries = ids.map { byID[$0]! }
        let indices = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
        guard entries.count <= 10_000 else { throw HistoryBoundary.limitError }
        let parents = Set(entries.compactMap { $0["parentUuid"]?.string })
        var leaves: Set<Int> = []
        for (index, row) in entries.enumerated() where !parents.contains(row["uuid"]!.string!) {
            var current: Int? = index, walked: Set<Int> = []
            while let position = current, walked.insert(position).inserted {
                try budget.consume(0)
                let entry = entries[position]
                if ["user", "assistant"].contains(entry["type"]?.string ?? "") { leaves.insert(position); break }
                current = entry["parentUuid"]?.string.flatMap { indices[$0] }
            }
        }
        guard let leaf = leaves.filter({ visible(entries[$0]) }).max() ?? leaves.max() else { complete = false; return [] }
        var path: [Int] = [], visited: Set<Int> = [], current: Int? = leaf
        while let index = current {
            try budget.consume(0)
            guard visited.insert(index).inserted else { complete = false; break }
            path.append(index)
            let parent = entries[index]["parentUuid"]?.string
            current = parent.flatMap { indices[$0] }
            if parent != nil, current == nil { complete = false }
        }
        path.reverse() // logicalParentUuid is intentionally not followed across compaction.

        // One API assistant response can be split across entries with parallel tool results.
        // Recover siblings and their results after the response's last on-chain entry.
        var groups: [String: [Int]] = [:], anchors: [String: Int] = [:], owners: [String: Int] = [:], ambiguous: Set<String> = []
        for (index, row) in entries.enumerated() where visible(row) && row["type"]?.string == "assistant" {
            guard let response = row["message"]?.object?["id"]?.string else { continue }
            groups[response, default: []].append(index)
            for call in blockIDs(row, type: "tool_use", key: "id") {
                if let previous = owners[call], entries[previous]["message"]?.object?["id"]?.string != response { ambiguous.insert(call) }
                owners[call] = index
            }
        }
        for index in path where entries[index]["type"]?.string == "assistant" {
            if let response = entries[index]["message"]?.object?["id"]?.string { anchors[response] = index }
        }
        var answered = Set(path.flatMap { blockIDs(entries[$0], type: "tool_result", key: "tool_use_id") })
        var inserts: [Int: [Int]] = [:]
        for (response, anchor) in anchors {
            let group = groups[response] ?? [], members = Set(group)
            var additions = group.filter { !visited.contains($0) }
            for (index, row) in entries.enumerated() where visible(row) && row["type"]?.string == "user" && !visited.contains(index) {
                try budget.consume(0)
                let calls = blockIDs(row, type: "tool_result", key: "tool_use_id")
                guard !calls.isEmpty else { continue }
                let parent = row["parentUuid"]?.string.flatMap { indices[$0] }
                let direct = parent.map { members.contains($0) && sameWriter(row, entries[$0]) } ?? false
                let linked = calls.contains { call in
                    !answered.contains(call) && !ambiguous.contains(call) && owners[call].map { members.contains($0) && sameWriter(row, entries[$0]) } == true
                }
                if direct || linked { additions.append(index); answered.formUnion(calls) }
            }
            additions.sort()
            additions = additions.filter { visited.insert($0).inserted }
            inserts[anchor] = additions
        }
        return path.flatMap { index in [entries[index]] + (inserts[index] ?? []).map { entries[$0] } }
    }
    private static func blockIDs(_ row: [String: JSONValue], type: String, key: String) -> [String] {
        (row["message"]?.object?["content"]?.array ?? []).compactMap { $0.object?["type"]?.string == type ? $0.object?[key]?.string : nil }
    }
    private static func sameWriter(_ a: [String: JSONValue], _ b: [String: JSONValue]) -> Bool {
        a["agentId"] == b["agentId"] && (a["isSidechain"] == .bool(true)) == (b["isSidechain"] == .bool(true))
    }
}
