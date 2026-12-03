import Foundation

/// The normal chat surface consumes documented JSON events, never terminal ANSI.
public struct StructuredCLIEvent: Equatable, Sendable {
    public let kind: String
    public let id: String
    public let text: String
    public init(_ kind: String, id: String = "", text: String = "") { self.kind = kind; self.id = id; self.text = text }
}

public enum StructuredCLI {
    public static func arguments(options: LocalCLIOptions, conversationID: String, resumeID: String?, sessionDirectory: String? = nil, systemInstructions: String? = nil) throws -> [String] {
        _ = try options.arguments(conversationID: conversationID, resumeID: resumeID)
        switch options.tool {
        case .shell: throw WorkbenchError.invalid("Shell 请在终端视图中使用。")
        case .claude:
            var args = ["--print", "--output-format", "stream-json", "--verbose"]
            if let systemInstructions { args += ["--append-system-prompt", systemInstructions, "--system-prompt-snapshot", "off"] }
            args += options.claudeEffortArguments
            if !options.model.isEmpty { args += ["--model", options.model] }
            args += options.fullAccess ? ["--dangerously-skip-permissions"] : ["--permission-mode", "dontAsk"]
            args += resumeID.map { ["--resume", $0] } ?? ["--session-id", conversationID]
            return args
        case .codex:
            var args = ["exec", "--json", "--skip-git-repo-check"]
            if let systemInstructions { args += ["-c", try SessionContextFiles.codexOverride(systemInstructions)] }
            if !options.effort.isEmpty { args += ["-c", "model_reasoning_effort=\"\(options.effort)\""] }
            if !options.model.isEmpty { args += ["--model", options.model] }
            args += options.fullAccess ? ["--dangerously-bypass-approvals-and-sandbox"] : ["--sandbox", "read-only", "-c", "approval_policy=\"never\""]
            if let resumeID { args += ["resume", resumeID] }
            return args + ["-"]
        case .antigravity:
            var args = ["--input-format", "stream-json", "--output-format", "stream-json"]
            if !options.effort.isEmpty { args += ["--effort", options.effort] }
            if !options.model.isEmpty { args += ["--model", options.model] }
            if options.fullAccess { args += ["--dangerously-skip-permissions"] } else { args += ["--mode", "plan"] }
            if let resumeID { args += ["--conversation", resumeID] }
            return args
        case .dsh:
            throw WorkbenchError.unavailable("当前工作台的 DSH 结构化通道与已核验 CLI 协议不兼容，请使用终端；模型与强度由 DSH 本机配置管理。")
        case .piagent:
            var args = ["--mode", "json", "--print", "--session-id", conversationID]
            if !options.effort.isEmpty { args += ["--thinking", options.effort] }
            if let sessionDirectory { args += ["--session-dir", sessionDirectory] }
            if !options.model.isEmpty { args += ["--model", options.model] }
            return args
        }
    }

    public static func input(_ prompt: String, tool: LocalCLITool) throws -> Data {
        if tool == .antigravity { return try JSONEncoder().encode(JSONValue.object(["event": .string("user"), "message": .object(["content": .string(prompt)])])) + Data([10]) }
        return Data(prompt.utf8)
    }

    public static func events(line: Data, tool: LocalCLITool) throws -> [StructuredCLIEvent] {
        let value = try JSONDecoder().decode(JSONValue.self, from: line)
        guard let row = value.object, let type = row["type"]?.string ?? row["event"]?.string else { return [] }
        if tool == .antigravity {
            if type == "init" { return [.init("session", id: row["conversation_id"]?.string ?? "")] }
            if type == "step_update", let step = row["step_update"]?.object {
                if step["step_type"]?.string == "agent_response", let delta = step["text_delta"]?.string { return [.init("assistant_delta", id: "response", text: delta)] }
                if let name = step["tool_name"]?.string ?? step["tool_info"]?.object?["name"]?.string {
                    return [.init("tool", id: "step:\(step["step_index"]?.integer ?? 0)", text: name + "\n" + (step["state"]?.string ?? ""))]
                }
            }
            if type == "result", let result = row["result"]?.object {
                var events: [StructuredCLIEvent] = []
                if let id = result["conversation_id"]?.string { events.append(.init("session", id: id)) }
                if let answer = result["response"]?.string { events.append(.init("assistant", id: "response", text: answer)) }
                events.append(result["status"]?.string == "SUCCESS" ? .init("complete") : .init("error", text: "Antigravity 未完成本轮：" + (result["status"]?.string ?? "unknown")))
                return events
            }
            return []
        }
        if tool == .dsh {
            switch type {
            case "session": return [.init("session", id: row["sessionId"]?.string ?? "")]
            case "text": return [.init("assistant_delta", id: "response", text: row["text"]?.string ?? "")]
            case "tool_call", "tool_result": return [.init("tool", id: row["callId"]?.string ?? "tool", text: (row["tool"]?.string ?? "工具结果") + "\n" + (row["status"]?.string ?? "运行中"))]
            case "error": return [.init("error", text: row["message"]?.string ?? "DSH 执行失败")]
            case "final":
                var events = [StructuredCLIEvent("assistant", id: "response", text: row["text"]?.string ?? "")]
                if let id = row["sessionId"]?.string { events.append(.init("session", id: id)) }
                events.append(row["reason"]?.object?["kind"]?.string == "completed" ? .init("complete") : .init("error", text: "DSH 本轮未完成"))
                return events
            default: return []
            }
        }
        if tool == .piagent {
            switch type {
            case "session": return [.init("session", id: row["id"]?.string ?? "")]
            case "message_end":
                guard let message = row["message"]?.object, message["role"]?.string == "assistant" else { return [] }
                let answer = message["content"]?.array?.compactMap { block -> String? in block.object?["type"]?.string == "text" ? block.object?["text"]?.string : nil }.joined(separator: "\n") ?? ""
                if message["stopReason"]?.string == "error" { return [.init("error", text: message["errorMessage"]?.string ?? "Pi 执行失败")] }
                return answer.isEmpty ? [] : [.init("assistant", id: "message:\(message["timestamp"]?.integer ?? 0)", text: answer)]
            case "tool_execution_start", "tool_execution_end": return [.init("tool", id: row["toolCallId"]?.string ?? "tool", text: (row["toolName"]?.string ?? "工具") + "\n" + (type == "tool_execution_start" ? "运行中" : row["isError"] == .bool(true) ? "失败" : "完成"))]
            case "agent_settled": return row["aborted"] == .bool(true) ? [.init("error", text: "Pi 本轮已取消")] : [.init("complete")]
            default: return []
            }
        }
        if tool == .codex {
            switch type {
            case "thread.started": return [.init("session", id: row["thread_id"]?.string ?? "")]
            case "turn.completed": return [.init("complete")]
            case "turn.failed", "error": return [.init("error", text: row["error"]?.object?["message"]?.string ?? row["message"]?.string ?? "CLI 执行失败")]
            case "item.started", "item.updated", "item.completed":
                guard let item = row["item"]?.object else { return [] }
                let id = item["id"]?.string ?? UUID().uuidString
                switch item["type"]?.string {
                case "agent_message": return [.init("assistant", id: id, text: item["text"]?.string ?? "")]
                case "command_execution":
                    let fullOutput = item["aggregated_output"]?.string ?? ""
                    let displayedOutput: String
                    if fullOutput.count > 16000 {
                        displayedOutput = "[输出过长，仅展示末尾 16,000 字符（原始共 \(fullOutput.count) 字符）]\n" + String(fullOutput.suffix(16000))
                    } else {
                        displayedOutput = fullOutput
                    }
                    return [.init("tool", id: id, text: (item["command"]?.string ?? "执行命令") + "\n" + (item["status"]?.string ?? "") + "\n" + displayedOutput)]
                case "file_change":
                    let paths = item["changes"]?.array?.compactMap { $0.object?["path"]?.string }.joined(separator: "\n") ?? ""
                    return [.init("tool", id: id, text: "文件变更\n" + paths)]
                case "mcp_tool_call", "web_search": return [.init("tool", id: id, text: item["tool"]?.string ?? item["query"]?.string ?? "工具调用")]
                default: return [] // Deliberative/reasoning payloads are not chat messages.
                }
            default: return []
            }
        }
        var result: [StructuredCLIEvent] = []
        if let session = row["session_id"]?.string { result.append(.init("session", id: session)) }
        if type == "assistant", let message = row["message"]?.object {
            let id = message["id"]?.string ?? UUID().uuidString
            for (index, content) in (message["content"]?.array ?? []).enumerated() {
                guard let block = content.object else { continue }
                if block["type"]?.string == "text" { result.append(.init("assistant", id: "\(id):\(index)", text: block["text"]?.string ?? "")) }
                if block["type"]?.string == "tool_use" { result.append(.init("tool", id: block["id"]?.string ?? "\(id):\(index)", text: block["name"]?.string ?? "工具调用")) }
            }
        }
        if type == "result" {
            if row["is_error"] == .bool(true) {
                result.append(.init("error", text: row["errors"]?.array?.compactMap(\.string).joined(separator: "\n") ?? row["result"]?.string ?? "CLI 执行失败"))
            } else { result.append(.init("complete")) }
        }
        return result
    }
}

public struct NativeAgentBridgeRequest: Decodable, Sendable {
    public let id: String
    public let op: String
    public let conversationID: String?
    public let title: String?
    public let tool: String?
    public let model: String?
    public let effort: String?
    public let fullAccess: Bool?
    public let text: String?
    public let projectID: String?
    public let workspaceToken: String?
    public let attachmentIDs: [String]?
    public let path: String?
    public let directoryName: String?
    public let archived: Bool?
    public let roleName: String?
    public let instructions: String?
    public let personaID: String?
    public let coreCharter: String?
    public let workflowRules: [String]?
    public let playbookMarkdown: String?
    public let sourceToken: String?
    public let cursor: String?
    public let limit: Int?
    public let cloudSyncEnabled: Bool?
    public let files: [AttachedFile]?
    public struct AttachedFile: Decodable, Sendable { public let name: String; public let data: String }
    public static func decode(_ body: Any) throws -> Self {
        let keys: Set<String> = ["id", "op", "conversationID", "title", "tool", "model", "effort", "fullAccess", "text", "projectID", "workspaceToken", "attachmentIDs", "path", "directoryName", "archived", "files", "roleName", "instructions", "personaID", "coreCharter", "workflowRules", "playbookMarkdown", "sourceToken", "cursor", "limit", "cloudSyncEnabled"]
        guard let object = body as? [String: Any], Set(object.keys).isSubset(of: keys) else { throw WorkbenchError.invalid("未知会话字段") }
        let bytes = try JSONSerialization.data(withJSONObject: body)
        guard bytes.count <= 16 * 1024 * 1024 else { throw WorkbenchError.invalid("单次附件不能超过 10 MB") }
        let value = try JSONDecoder().decode(Self.self, from: bytes)
        guard UUID(uuidString: value.id) != nil,
              ["capabilities", "list", "read", "create", "send", "stop", "rename", "archive", "chooseWorkspace", "chooseFiles", "attachFiles", "listFiles", "readFile", "configure", "openBrowser", "newWindow", "personas", "persona", "refreshContext", "historyList", "historyRead", "historyOpen", "installCLI", "installStatus"].contains(value.op),
              (value.text?.utf8.count ?? 0) <= 100_000,
              (value.title?.utf8.count ?? 0) <= 512,
              (value.roleName?.utf8.count ?? 0) <= 200,
              (value.instructions?.utf8.count ?? 0) <= 20000,
              (value.coreCharter?.count ?? 0) <= 2400,
              (value.workflowRules?.count ?? 0) <= 20,
              value.workflowRules?.allSatisfy({ $0.count <= 500 }) ?? true,
              (value.playbookMarkdown?.count ?? 0) <= 30000,
              (value.personaID?.utf8.count ?? 0) <= 100,
              (value.sourceToken?.utf8.count ?? 0) <= 100,
              (value.cursor?.utf8.count ?? 0) <= 4096,
              value.limit.map({ (1...100).contains($0) }) ?? true,
              (value.attachmentIDs?.count ?? 0) <= 20,
              (value.files?.count ?? 0) <= 20 else { throw WorkbenchError.invalid("会话请求不符合约定") }
        if let id = value.conversationID { try Identifiers.requireUUID7(id) }
        return value
    }
}
