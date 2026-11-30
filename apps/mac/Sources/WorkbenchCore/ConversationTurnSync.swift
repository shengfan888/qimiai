import CryptoKit
import Foundation

struct ConversationSyncMessage: Codable {
    let id: String
    let role: String
    let text: String
    let createdAt: Date
}

struct ConversationSyncDocument: Codable { let messages: [ConversationSyncMessage] }

struct ConversationLegacyCheckpoint: Codable {
    var sequence: Int64
    var key: String
    var payload: JSONValue
    var digest: String
    var delivered: Bool
}

struct ConversationSyncedMessage: Codable {
    let id: String
    let role: String
    let byteCount: Int
    let digest: String
    let final: Bool

    init(id: String, role: String, bytes: Data, final: Bool) {
        self.id = id; self.role = role; byteCount = bytes.count
        digest = ConversationTurnPlanner.digest(bytes); self.final = final
    }
}

struct ConversationMessageUpdate: Codable {
    let index: Int
    let message: ConversationSyncedMessage
}

struct ConversationSyncRejection: Codable {
    let status: Int?
    let code: String
    var error: WorkbenchError { status.map { .http($0, code) } ?? .conflict(code) }

    static func permanent(_ error: Error) -> Self? {
        switch error {
        case WorkbenchError.http(let status, let code):
            guard (400..<500).contains(status), ![401, 408, 429].contains(status),
                  code != "transaction_conflict" else { return nil }
            return .init(status: status, code: code)
        case WorkbenchError.conflict(let message), WorkbenchError.invalid(let message):
            return .init(status: nil, code: message)
        default: return nil
        }
    }
}

struct ConversationTurnPending: Codable {
    let sequence: Int64
    let key: String
    let payload: JSONValue
    let encodedBody: Data
    let metadata: JSONValue?
    let updates: [ConversationMessageUpdate]
    var rejection: ConversationSyncRejection?
}

struct ConversationTurnCheckpoint: Codable {
    var sequence: Int64 = 0
    var incremental = false
    var metadata: JSONValue?
    var messages: [ConversationSyncedMessage] = []
    var pending: ConversationTurnPending?

    init() {}

    init(legacy: ConversationLegacyCheckpoint) throws {
        guard legacy.delivered, legacy.sequence > 0,
              let fields = legacy.payload.object,
              fields["sync_sequence"]?.integer == legacy.sequence,
              let original = fields["messages"]?.array else {
            throw WorkbenchError.conflict("旧快照检查点不完整，未跳过未确认请求")
        }
        sequence = legacy.sequence
        metadata = .object(fields.filter { ConversationTurnPlanner.metadataKeys.contains($0.key) })
        messages = try original.map { value in
            guard let message = value.object, let id = message["id"]?.string,
                  let role = message["role"]?.string, let text = message["text"]?.string else {
                throw WorkbenchError.conflict("旧快照消息不完整；原始检查点仍保留")
            }
            // Promotion imports legacy messages as unfinished, matching the server.
            return ConversationSyncedMessage(id: id, role: role, bytes: Data(text.utf8), final: false)
        }
        guard Set(messages.map(\.id)).count == messages.count else {
            throw WorkbenchError.conflict("旧快照消息 ID 重复；原始检查点仍保留")
        }
    }

    mutating func accept(_ request: ConversationTurnPending) throws {
        guard sequence < Int64.max, request.sequence == sequence + 1 else {
            throw WorkbenchError.conflict("本机确认游标发生变化；原请求仍保留")
        }
        for update in request.updates {
            if update.index == messages.count { messages.append(update.message) }
            else if messages.indices.contains(update.index), messages[update.index].id == update.message.id {
                messages[update.index] = update.message
            } else { throw WorkbenchError.conflict("消息确认顺序不一致；原请求仍保留") }
        }
        sequence = request.sequence; incremental = true
        if let metadata = request.metadata { self.metadata = metadata }
        pending = nil
    }
}

enum ConversationTurnPlanner {
    // Strictly below the API's 2 MiB envelope, measured after JSON escaping and UTF-8.
    static let maximumBodyBytes = 2 * 1024 * 1024 - 1
    static let maximumMessageScalars = 1_000_000
    static let metadataKeys: Set<String> = ["title", "agent", "workspace_label", "project_id",
        "state", "archived", "role_name", "model", "effort"]

    static func encoded(_ value: JSONValue) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func metadata(_ record: LocalConversation) -> JSONValue {
        let model = record.options?.model ?? ""
        let effort = record.options?.effort ?? ""
        let workspace = URL(fileURLWithPath: record.workspace).lastPathComponent
        var fields: [String: JSONValue] = [:]
        fields["title"] = .string(String(record.title.prefix(300)))
        fields["agent"] = .string(record.tool == "piagent" ? "pi" : record.tool)
        fields["workspace_label"] = .string(String(workspace.prefix(200)))
        fields["project_id"] = record.projectID.map { JSONValue.string($0.lowercased()) } ?? .null
        fields["state"] = .string(record.state.rawValue)
        fields["archived"] = .bool(record.archived)
        fields["role_name"] = record.roleName.map(JSONValue.string) ?? .null
        fields["model"] = model.isEmpty ? .null : .string(model)
        fields["effort"] = effort.isEmpty ? .null : .string(effort)
        return .object(fields)
    }

    static func next(record: LocalConversation, document: ConversationSyncDocument,
                     state: ConversationTurnCheckpoint, stable: Bool) throws -> ConversationTurnPending? {
        guard state.sequence < Int64.max else { throw WorkbenchError.conflict("同步序号已用尽；本机历史仍保留") }
        let currentMetadata = metadata(record)
        if let old = state.metadata?.object, let current = currentMetadata.object {
            let oldProject = old["project_id"]?.string?.lowercased()
            let currentProject = current["project_id"]?.string?.lowercased()
            guard old["agent"] == current["agent"], oldProject == currentProject else {
                throw WorkbenchError.conflict("云端会话的执行框架和项目归属不可更改；本机修改与已同步历史仍保留")
            }
        }
        guard document.messages.count >= state.messages.count,
              zip(state.messages, document.messages).allSatisfy({ $0.0.id == $0.1.id }) else {
            throw WorkbenchError.conflict("本机消息缺失或顺序变化；未截断云端历史")
        }
        var ids: Set<String> = []
        for message in document.messages {
            guard !message.id.isEmpty, message.id.unicodeScalars.count <= 200,
                  ids.insert(message.id).inserted,
                  ["user", "assistant", "tool", "error", "system"].contains(message.role) else {
                throw WorkbenchError.invalid("消息标识或角色不符合云端合同；完整历史仍保存在本机")
            }
            guard message.text.unicodeScalars.count <= maximumMessageScalars else {
                throw WorkbenchError.invalid("单条消息超过云端 100 万字符上限；未截断，完整消息仍保存在本机")
            }
        }
        let sendMetadata = currentMetadata != state.metadata || !state.incremental
        let formatter = ISO8601DateFormatter()
        var envelope: [String: JSONValue] = ["sync_sequence": .integer(state.sequence + 1),
            "local_updated_at": .string(formatter.string(from: record.updatedAt))]
        if sendMetadata { envelope["session"] = currentMetadata }
        var messages: [JSONValue] = []
        var updates: [ConversationMessageUpdate] = []
        // Desktop starts each run with a fresh user ID and gives provider messages
        // a run-specific ID. Earlier runs are immutable even while this run streams.
        let stablePrefix = stable ? document.messages.count :
            (record.state == .running ? document.messages.lastIndex(where: { $0.role == "user" }) ?? 0 : 0)

        func body(_ values: [JSONValue]) -> JSONValue {
            var fields = envelope; fields["messages"] = .array(values); return .object(fields)
        }
        for (index, message) in document.messages.enumerated() {
            let prior = state.messages.indices.contains(index) ? state.messages[index] : nil
            // Running tool updates replace status/body. Defer this suffix instead of
            // skipping the tool and assigning later messages an incorrect cloud order.
            if index >= stablePrefix && !stable && message.role == "tool" { break }
            let bytes = Data(message.text.utf8)
            let previousCount = prior?.byteCount ?? 0
            if let prior {
                guard prior.role == message.role, bytes.count >= previousCount,
                      digest(Data(bytes.prefix(previousCount))) == prior.digest else {
                    throw WorkbenchError.conflict("消息正文不是已确认内容的前缀扩展；本机原件和云端历史均已保留")
                }
                if prior.final && bytes.count != previousCount {
                    throw WorkbenchError.conflict("已完成的云端消息发生本机修改；未覆盖历史")
                }
            }
            let final = prior?.final == true || index < stablePrefix
            if let prior, previousCount == bytes.count, prior.final == final { continue }
            let suffix = String(decoding: bytes.dropFirst(previousCount), as: UTF8.self)
            func update(_ text: String, final: Bool) -> JSONValue {
                var fields: [String: JSONValue] = ["id": .string(message.id), "role": .string(message.role),
                    "text": .string(text), "operation": .string("append"), "final": .bool(final)]
                // Existing creation timestamps are immutable; older Desktop versions
                // regenerated them during deltas. Omit them on updates and promotion.
                if prior == nil { fields["created_at"] = .string(formatter.string(from: message.createdAt)) }
                return .object(fields)
            }
            var delta = suffix
            var finish = final
            if try encoded(body(messages + [update(delta, final: finish)])).count > maximumBodyBytes {
                if !messages.isEmpty { break }
                let scalars = Array(suffix.unicodeScalars)
                var low = 0, high = scalars.count
                while low < high {
                    let middle = (low + high + 1) / 2
                    let candidate = String(String.UnicodeScalarView(scalars.prefix(middle)))
                    if try encoded(body([update(candidate, final: false)])).count <= maximumBodyBytes { low = middle }
                    else { high = middle - 1 }
                }
                guard low > 0 else { throw WorkbenchError.invalid("增量元数据超过请求上限；原件仍保存在本机") }
                delta = String(String.UnicodeScalarView(scalars.prefix(low))); finish = false
            }
            messages.append(update(delta, final: finish))
            let confirmed = Data(bytes.prefix(previousCount + delta.utf8.count))
            updates.append(.init(index: index, message: .init(id: message.id, role: message.role,
                bytes: confirmed, final: finish)))
            if messages.count == 100 || confirmed.count < bytes.count { break }
        }
        guard sendMetadata || !messages.isEmpty else { return nil }
        let payload = body(messages), encodedBody = try encoded(payload)
        guard encodedBody.count <= maximumBodyBytes else {
            throw WorkbenchError.invalid("增量请求超过 2 MiB；完整内容仍保存在本机")
        }
        return ConversationTurnPending(sequence: state.sequence + 1, key: Identifiers.uuid7(),
            payload: payload, encodedBody: encodedBody, metadata: sendMetadata ? currentMetadata : nil,
            updates: updates, rejection: nil)
    }
}
