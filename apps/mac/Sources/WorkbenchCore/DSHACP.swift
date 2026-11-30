import Foundation

public struct DSHACPChoice: Equatable, Sendable {
    public let value: String
    public let name: String
}

public struct DSHACPConfigOption: Equatable, Sendable {
    public let id: String
    public let name: String
    public let currentValue: String
    public let choices: [DSHACPChoice]
}

public struct DSHACPInitialization: Equatable, Sendable {
    public let agentName: String
    public let version: String
    public let canResume: Bool
    public let canLoadHistory: Bool
}

public struct DSHACPSessionMetadata: Equatable, Sendable {
    public let sessionID: String
    public let canResume: Bool
    public let canLoadHistory: Bool
    public let configOptions: [DSHACPConfigOption]
    public let modes: [DSHACPChoice]
    public var models: [DSHACPChoice] { configOptions.first { $0.id == "model" }?.choices ?? [] }
    public var efforts: [DSHACPChoice] { configOptions.first { $0.id == "reasoning_effort" }?.choices ?? [] }
}

public struct DSHACPPermissionOption: Equatable, Sendable {
    public let id: String
    public let name: String
    public let kind: String
}

public struct DSHACPPermissionRequest: Equatable, Sendable {
    public let sessionID: String
    public let toolCallID: String
    public let title: String
    public let options: [DSHACPPermissionOption]
}

/// DSH 0.1.5-rc.2's documented ACP v1 transport. Keep this actor in the native
/// supervisor across turns. It never launches a shell or edits a CLI config file.
/// fullAccess controls only ACP permission answers; it is not an OS sandbox.
public actor DSHACPConnection {
    public typealias EventHandler = @Sendable ([StructuredCLIEvent]) async -> Void
    /// Return an advertised one-shot option ID, or nil to cancel. Persistent and
    /// unknown approval kinds are never accepted, even from this callback.
    public typealias PermissionHandler = @Sendable (DSHACPPermissionRequest) async -> String?
    public static let arguments = ["--profile", "acp"]
    private let executable: URL
    private let directory: URL
    private let fullAccess: Bool
    private let onEvent: EventHandler
    private let permissionHandler: PermissionHandler?
    private var process: StructuredProcess?
    private var writer: (@Sendable (Data) async throws -> Void)?
    private var testTransport = false
    private var reader: Task<Void, Never>?
    private var buffer = Data()
    private var byteCount = 0
    private var initialized = false
    private var initializing = false
    private var initialization: DSHACPInitialization?
    private var starting = false
    private var configuring = false
    private var sending = false
    private var turn: UInt64 = 0
    private var cancellationDeadline: Task<Void, Never>?
    private var closing = false
    private var closed = false
    private var cancelled = false
    private var protocolIssue = false
    private var nextID: Int64 = 0
    private var sessionID: String?
    private var canResume = false
    private var canLoad = false
    private var canClose = false
    private var options: [DSHACPConfigOption] = []
    private var earlyUpdates: [JSONValue] = []
    private var toolTitles: [String: String] = [:]
    private struct Pending {
        let continuation: CheckedContinuation<JSONValue, Error>
        let timeout: Task<Void, Never>
    }
    private var pending: [Int64: Pending] = [:]
    private struct PermissionPending {
        let id: JSONValue
        let task: Task<Void, Never>
    }
    private var permissions: [String: PermissionPending] = [:]

    public init(executable: URL, directory: URL, fullAccess: Bool,
                onEvent: @escaping EventHandler, permissionHandler: PermissionHandler? = nil) {
        self.executable = executable; self.directory = directory
        self.fullAccess = fullAccess; self.onEvent = onEvent; self.permissionHandler = permissionHandler
    }

    // Synthetic transport for protocol tests; no shell fixture or installed CLI is invoked.
    init(directory: URL, fullAccess: Bool, onEvent: @escaping EventHandler,
         permissionHandler: PermissionHandler? = nil,
         write: @escaping @Sendable (Data) async throws -> Void) {
        executable = URL(fileURLWithPath: "/synthetic-dsh")
        self.directory = directory; self.fullAccess = fullAccess
        self.onEvent = onEvent; self.permissionHandler = permissionHandler
        writer = write; testTransport = true
    }

    public func metadata() -> DSHACPSessionMetadata? {
        guard let sessionID else { return nil }
        // This installed DSH version does not expose session modes.
        return .init(sessionID: sessionID, canResume: canResume, canLoadHistory: canLoad,
                     configOptions: options, modes: [])
    }
    public var isOpen: Bool { !closed && !closing }

    /// Metadata-only handshake: does not create a session or send a model prompt.
    @discardableResult
    public func initialize() async throws -> DSHACPInitialization {
        if let initialization, !closed, !closing { return initialization }
        guard !closed, !closing, !initializing else { throw WorkbenchError.conflict("DSH 初始化正在进行或连接已关闭") }
        initializing = true
        defer { initializing = false }
        do {
            try launch()
            let result = try await request("initialize", .object([
                "protocolVersion": .integer(1), "clientCapabilities": .object([:]),
                "clientInfo": .object(["name": .string("fde-workbench"), "version": .string("0.1.0")])]))
            guard result.object?["protocolVersion"]?.integer == 1 else {
                throw WorkbenchError.unavailable("DSH ACP 协议版本不兼容")
            }
            let capabilities = result.object?["agentCapabilities"]?.object ?? [:]
            canResume = capabilities["sessionCapabilities"]?.object?["resume"]?.object != nil
            canClose = capabilities["sessionCapabilities"]?.object?["close"]?.object != nil
            canLoad = capabilities["loadSession"] == .bool(true)
            let info = result.object?["agentInfo"]?.object ?? [:]
            let value = DSHACPInitialization(agentName: String((info["name"]?.string ?? "DSH").prefix(200)),
                version: String((info["version"]?.string ?? "").prefix(100)),
                canResume: canResume, canLoadHistory: canLoad)
            initialized = true; initialization = value
            return value
        } catch { await fail(error); throw error }
    }

    @discardableResult
    public func start(resumeID: String? = nil) async throws -> DSHACPSessionMetadata {
        guard !closed, !closing, !starting, sessionID == nil else {
            throw WorkbenchError.conflict("DSH 连接已经启动或关闭")
        }
        if let resumeID { try DSHACPProtocol.validateID(resumeID) }
        guard directory.isFileURL, directory.path.hasPrefix("/"), !directory.path.contains("\0") else {
            throw WorkbenchError.invalid("DSH 需要绝对工作区路径")
        }
        starting = true
        defer { starting = false }
        do {
            _ = try await initialize()
            var params: [String: JSONValue] = ["cwd": .string(directory.path), "mcpServers": .array([])]
            if let resumeID {
                guard canResume else { throw WorkbenchError.unavailable("DSH 未声明 session/resume 能力；未重放或新建会话") }
                params["sessionId"] = .string(resumeID)
                sessionID = resumeID
            }
            let created = try await request(resumeID == nil ? "session/new" : "session/resume", .object(params))
            guard let identifier = resumeID ?? created.object?["sessionId"]?.string else {
                throw WorkbenchError.invalid("DSH 未返回会话 ID")
            }
            try DSHACPProtocol.validateID(identifier)
            sessionID = identifier
            options = try DSHACPProtocol.configOptions(created.object?["configOptions"])
            await onEvent([.init("session", id: identifier)])
            let queued = earlyUpdates; earlyUpdates.removeAll()
            for params in queued { try await update(params) }
            return metadata()!
        } catch {
            await fail(error)
            throw error
        }
    }

    /// Nil (and an empty model) inherits the CLI selection. Effort "" is sent only
    /// when explicitly supplied and advertised as the provider-default option.
    public func configure(model: String? = nil, effort: String? = nil) async throws -> DSHACPSessionMetadata {
        guard initialized, sessionID != nil, !closed, !closing, !starting, !sending, !configuring else {
            throw WorkbenchError.conflict("请在 DSH 本轮结束后调整配置")
        }
        configuring = true
        defer { configuring = false }
        if let model, !model.isEmpty { try await setOption("model", value: model) }
        if let effort { try await setOption("reasoning_effort", value: effort) }
        return metadata()!
    }

    public func send(_ text: String, model: String? = nil, effort: String? = nil) async throws {
        try Task.checkCancellation()
        guard initialized, let sessionID, !closed, !closing, !starting, !sending, !configuring else {
            throw WorkbenchError.conflict("DSH 未就绪或已有一轮运行中")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 100_000 else { throw WorkbenchError.invalid("DSH 消息为空或超过限制") }
        sending = true; turn &+= 1; cancelled = false; protocolIssue = false; byteCount = 0; toolTitles.removeAll()
        defer { sending = false; cancellationDeadline?.cancel(); cancellationDeadline = nil }
        do {
            if let model, !model.isEmpty { try await setOption("model", value: model) }
            if let effort { try await setOption("reasoning_effort", value: effort) }
            try Task.checkCancellation()
            guard !cancelled, !closed, !closing else { throw CancellationError() }
            let result = try await request("session/prompt", .object([
                "sessionId": .string(sessionID),
                "prompt": .array([.object(["type": .string("text"), "text": .string(text)])])]), timeout: 3600)
            let event = DSHACPProtocol.completion(result, cancelled: cancelled, protocolIssue: protocolIssue)
            await onEvent([event])
            if event.kind == "error" { throw WorkbenchError.unavailable(event.text) }
        } catch {
            // Errors carry only our bounded protocol description, never raw stderr or RPC data.
            if !(error is CancellationError) {
                await onEvent([.init("error", text: "DSH 本轮未正常完成；请检查本机 CLI 状态后继续。")])
            }
            throw error
        }
    }

    public func cancel() async {
        guard !closed, let sessionID else { return }
        cancelled = true
        if sending, cancellationDeadline == nil {
            let cancelledTurn = turn
            // Start the deadline before any write: a peer that stops reading
            // must not make cancellation wait forever on a full pipe.
            cancellationDeadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await self?.cancelExpired(turn: cancelledTurn)
            }
        }
        await cancelPermissions()
        do { try await write(.object(["jsonrpc": .string("2.0"), "method": .string("session/cancel"),
                                      "params": .object(["sessionId": .string(sessionID)])])) }
        catch { await fail(error) }
    }

    private func cancelExpired(turn cancelledTurn: UInt64) async {
        guard sending, turn == cancelledTurn, !closed else { return }
        // Force-close the owned transport/process rather than waiting for a
        // second RPC from an already unresponsive peer. Pending send fails and
        // the supervisor retains its local history as interrupted.
        await fail(WorkbenchError.unavailable("DSH 未在取消期限内结束，本机连接已关闭；历史保留"))
    }

    /// Closes this connection's one session then terminates its owned process.
    /// Account/workspace shutdown should await this rather than dropping a UI view.
    public func close() async {
        guard !closed, !closing else {
            // fail/another close may already be reaping. StructuredProcess
            // shares that wait, so shutdown never returns with its child alive.
            if let process { await process.terminateAndWait() }
            return
        }
        closing = true
        let deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await self?.fail(WorkbenchError.unavailable("DSH 关闭超时"), report: false)
        }
        defer { deadline.cancel() }
        await cancel()
        if canClose, let sessionID, !closed {
            _ = try? await request("session/close", .object(["sessionId": .string(sessionID)]), timeout: 5)
        }
        await fail(WorkbenchError.unavailable("DSH 连接已关闭"), report: false)
    }

    private func launch() throws {
        guard !testTransport else { return }
        let process = try StructuredProcess(executable: executable, arguments: Self.arguments,
            directory: directory, environment: LocalCLIOptions.launchEnvironment())
        self.process = process
        let queue = DispatchQueue(label: "fde.dsh-acp.write")
        writer = { data in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    do { try process.input.write(contentsOf: data); continuation.resume() }
                    catch { continuation.resume(throwing: error) }
                }
            }
        }
        DispatchQueue.global(qos: .utility).async {
            while let data = try? process.errorOutput.read(upToCount: 8192), !data.isEmpty {}
        }
        reader = Task.detached { [weak self] in
            do {
                while true {
                    // ACP peers wait for our next request. A fixed-size Foundation
                    // read on macOS pipes can wait to fill the buffer indefinitely.
                    let data = process.output.availableData
                    guard !data.isEmpty else { break }
                    guard let self else { return }
                    try await self.receive(data)
                }
                await self?.eof()
            } catch { await self?.fail(WorkbenchError.invalid("DSH ACP 输出无效或超过限制")) }
        }
    }

    private func setOption(_ id: String, value: String) async throws {
        guard let option = options.first(where: { $0.id == id }),
              option.choices.contains(where: { $0.value == value }), let sessionID else {
            throw WorkbenchError.unavailable("DSH 未声明可用的 \(id) 选项；未修改本机配置")
        }
        if option.currentValue == value { return }
        let result = try await request("session/set_config_option", .object([
            "sessionId": .string(sessionID), "configId": .string(id), "value": .string(value)]))
        options = try DSHACPProtocol.configOptions(result.object?["configOptions"])
        guard options.first(where: { $0.id == id })?.currentValue == value else {
            throw WorkbenchError.invalid("DSH 未确认配置更改")
        }
    }

    private func request(_ method: String, _ params: JSONValue, timeout: UInt64 = 30) async throws -> JSONValue {
        guard !closed, pending.count < 8 else { throw WorkbenchError.unavailable("DSH 连接不可用") }
        nextID += 1
        let id = nextID
        return try await withCheckedThrowingContinuation { continuation in
            let timer = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: timeout * 1_000_000_000) } catch { return }
                await self?.timedOut(id)
            }
            pending[id] = .init(continuation: continuation, timeout: timer)
            Task { [weak self] in
                do { try await self?.write(.object(["jsonrpc": .string("2.0"), "id": .integer(id),
                                                    "method": .string(method), "params": params])) }
                catch { await self?.fail(WorkbenchError.unavailable("DSH ACP 写入失败")) }
            }
        }
    }

    private func write(_ value: JSONValue) async throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= DSHACPProtocol.frameLimit, let writer else {
            throw WorkbenchError.invalid("DSH ACP 写入超限或连接未启动")
        }
        let timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 10 * 1_000_000_000) } catch { return }
            await self?.fail(WorkbenchError.unavailable("DSH ACP 管道写入超时"))
        }
        defer { timeout.cancel() }
        try await writer(data + Data([10]))
    }

    // Newline framing deliberately handles split UTF-8 bytes before decoding JSON.
    func receive(_ data: Data) async throws {
        guard !closed else { return }
        byteCount += data.count
        guard byteCount <= 32 * 1024 * 1024 else { throw WorkbenchError.invalid("DSH 本轮协议输出超过限制") }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 10) {
            let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
            guard line.count <= DSHACPProtocol.frameLimit else { throw WorkbenchError.invalid("DSH ACP 帧超过限制") }
            if line.isEmpty { continue }
            let message = try JSONDecoder().decode(JSONValue.self, from: line)
            guard let row = message.object, row["jsonrpc"]?.string == "2.0" else {
                throw WorkbenchError.invalid("DSH 未返回 JSON-RPC 2.0")
            }
            if let method = row["method"]?.string {
                if let id = row["id"] { try await serverRequest(method, id: id, params: row["params"] ?? .null) }
                else if method == "session/update" { try await update(row["params"] ?? .null) }
            } else if let id = row["id"]?.integer, let waiting = pending.removeValue(forKey: id) {
                waiting.timeout.cancel()
                if let code = row["error"]?.object?["code"]?.integer {
                    waiting.continuation.resume(throwing: WorkbenchError.unavailable("DSH ACP 请求失败（\(code)）"))
                } else if let result = row["result"], row["error"] == nil {
                    waiting.continuation.resume(returning: result)
                } else {
                    waiting.continuation.resume(throwing: WorkbenchError.invalid("DSH ACP 响应缺少结果"))
                }
            } else { throw WorkbenchError.invalid("DSH ACP 响应无法关联请求") }
        }
        guard buffer.count <= DSHACPProtocol.frameLimit else { throw WorkbenchError.invalid("DSH ACP 帧超过限制") }
    }

    private func update(_ params: JSONValue) async throws {
        if starting, sessionID == nil {
            guard earlyUpdates.count < 32 else { throw WorkbenchError.invalid("DSH 会话初始化更新过多") }
            earlyUpdates.append(params); return
        }
        guard let row = params.object, row["sessionId"]?.string == sessionID, let update = row["update"]?.object else {
            throw WorkbenchError.invalid("DSH 更新不属于当前会话")
        }
        if update["sessionUpdate"]?.string == "config_option_update" {
            options = try DSHACPProtocol.configOptions(update["configOptions"])
            return
        }
        let events = try DSHACPProtocol.events(update, toolTitles: &toolTitles)
        if !events.isEmpty { await onEvent(events) }
    }

    private func serverRequest(_ method: String, id: JSONValue, params: JSONValue) async throws {
        guard id.string != nil || id.integer != nil else { throw WorkbenchError.invalid("DSH 请求 ID 无效") }
        guard method == "session/request_permission" else {
            protocolIssue = true
            try await write(.object(["jsonrpc": .string("2.0"), "id": id,
                "error": .object(["code": .integer(-32601), "message": .string("Client method not supported")])]))
            await onEvent([.init("error", text: "DSH 请求了工作台不支持的客户端操作，已拒绝。")])
            return
        }
        let key = String(decoding: try JSONEncoder().encode(id), as: UTF8.self)
        guard permissions[key] == nil, permissions.count < 16 else { throw WorkbenchError.invalid("DSH 审批请求冲突或过多") }
        let permission = try? DSHACPProtocol.permission(params, expectedSessionID: sessionID)
        guard let permission else {
            protocolIssue = true
            try await respondPermission(id, option: nil)
            await onEvent([.init("error", text: "DSH 审批格式或选项未知，已拒绝。")])
            return
        }
        let task = Task { [weak self, permissionHandler, fullAccess] in
            let selection: String?
            if let permissionHandler { selection = await permissionHandler(permission) }
            else { selection = permission.options.first(where: { $0.kind == (fullAccess ? "allow_once" : "reject_once") })?.id }
            await self?.finishPermission(key, request: permission, selection: selection)
        }
        permissions[key] = .init(id: id, task: task)
        Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 60 * 1_000_000_000) } catch { return }
            await self?.expirePermission(key)
        }
    }

    private func finishPermission(_ key: String, request: DSHACPPermissionRequest, selection: String?) async {
        guard let pending = permissions.removeValue(forKey: key), !closed else { return }
        let chosen = !cancelled ? selection.flatMap { value in request.options.first(where: { $0.id == value })?.id } : nil
        do { try await respondPermission(pending.id, option: chosen) }
        catch { await fail(WorkbenchError.unavailable("DSH 审批响应发送失败")) }
        await onEvent([.init("tool", id: request.toolCallID,
            text: request.title + "\n" + (chosen == nil ? "审批已取消" : "审批已按所选一次性选项处理"))])
    }

    private func respondPermission(_ id: JSONValue, option: String?) async throws {
        let outcome: JSONValue = option.map { .object(["outcome": .string("selected"), "optionId": .string($0)]) }
            ?? .object(["outcome": .string("cancelled")])
        try await write(.object(["jsonrpc": .string("2.0"), "id": id,
                                "result": .object(["outcome": outcome])]))
    }

    private func expirePermission(_ key: String) async {
        guard let pending = permissions.removeValue(forKey: key), !closed else { return }
        pending.task.cancel()
        try? await respondPermission(pending.id, option: nil)
        await onEvent([.init("error", text: "DSH 审批等待超时，已取消。")])
        protocolIssue = true
    }

    private func cancelPermissions() async {
        let waiting = permissions; permissions.removeAll()
        for pending in waiting.values {
            pending.task.cancel()
            try? await respondPermission(pending.id, option: nil)
        }
    }

    private func timedOut(_ id: Int64) async {
        guard pending[id] != nil else { return }
        await fail(WorkbenchError.unavailable("DSH ACP 请求超时；未自动重发"))
    }

    private func eof() async {
        await fail(WorkbenchError.unavailable(buffer.isEmpty ? "DSH ACP 进程已退出" : "DSH ACP 输出在帧中断开"), report: !closing)
    }

    private func fail(_ error: Error, report: Bool = true) async {
        guard !closed else { return }
        closed = true
        cancellationDeadline?.cancel(); cancellationDeadline = nil
        let requests = pending; pending.removeAll()
        for pending in requests.values { pending.timeout.cancel(); pending.continuation.resume(throwing: error) }
        for pending in permissions.values { pending.task.cancel() }
        permissions.removeAll(); buffer.removeAll(); writer = nil
        if let process { await process.terminateAndWait() }
        process = nil; reader?.cancel(); reader = nil
        if report { await onEvent([.init("error", text: "DSH ACP 连接中断，未自动重发当前任务。")]) }
    }
}

/// Pure, bounded ACP projections shared with synthetic protocol regression tests.
enum DSHACPProtocol {
    static let frameLimit = 1024 * 1024
    static func validateID(_ id: String) throws {
        guard !id.isEmpty, id.utf8.count <= 200, !id.contains("\0") else {
            throw WorkbenchError.invalid("DSH 会话 ID 无效")
        }
    }

    static func configOptions(_ value: JSONValue?) throws -> [DSHACPConfigOption] {
        guard let value else { return [] }
        guard let rows = value.array, rows.count <= 32 else { throw WorkbenchError.invalid("DSH 配置选项超限") }
        return try rows.compactMap { value in
            guard let row = value.object, let id = row["id"]?.string,
                  let name = row["name"]?.string else { throw WorkbenchError.invalid("DSH 配置选项无效") }
            guard row["type"]?.string == "select" else { return nil }
            guard let current = row["currentValue"]?.string, let values = row["options"]?.array,
                  values.count <= 256 else { throw WorkbenchError.invalid("DSH 配置选项无效") }
            let flat = values.flatMap { $0.object?["options"]?.array ?? [$0] }
            guard flat.count <= 512 else { throw WorkbenchError.invalid("DSH 模型选项过多") }
            let choices = try flat.map { option -> DSHACPChoice in
                guard let value = option.object?["value"]?.string, let name = option.object?["name"]?.string,
                      value.utf8.count <= 1000, name.utf8.count <= 500 else { throw WorkbenchError.invalid("DSH 配置选项无效") }
                return .init(value: value, name: name)
            }
            guard id.utf8.count <= 100, name.utf8.count <= 500, current.utf8.count <= 1000,
                  Set(choices.map(\.value)).count == choices.count else { throw WorkbenchError.invalid("DSH 配置选项冲突") }
            return .init(id: id, name: name, currentValue: current, choices: choices)
        }
    }

    static func permission(_ params: JSONValue, expectedSessionID: String?) throws -> DSHACPPermissionRequest {
        guard let row = params.object, let session = row["sessionId"]?.string, session == expectedSessionID,
              let tool = row["toolCall"]?.object, let id = tool["toolCallId"]?.string,
              let entries = row["options"]?.array, !entries.isEmpty, entries.count <= 8 else {
            throw WorkbenchError.invalid("DSH 审批请求无效")
        }
        try validateID(id)
        let options = try entries.map { entry -> DSHACPPermissionOption in
            guard let row = entry.object, let id = row["optionId"]?.string,
                  let name = row["name"]?.string, let kind = row["kind"]?.string,
                  ["allow_once", "reject_once"].contains(kind), name.utf8.count <= 500 else {
                throw WorkbenchError.invalid("DSH 审批选项未知")
            }
            try validateID(id)
            return .init(id: id, name: name, kind: kind)
        }
        guard Set(options.map(\.id)).count == options.count else { throw WorkbenchError.invalid("DSH 审批选项重复") }
        return .init(sessionID: session, toolCallID: id,
                     title: String((tool["title"]?.string ?? "工具权限请求").prefix(500)), options: options)
    }

    static func events(_ row: [String: JSONValue], toolTitles: inout [String: String]) throws -> [StructuredCLIEvent] {
        switch row["sessionUpdate"]?.string {
        case "agent_message_chunk":
            guard let content = row["content"]?.object, content["type"]?.string == "text",
                  let text = content["text"]?.string else { return [] }
            let id = row["messageId"]?.string ?? "response"
            try validateID(id)
            return [.init("assistant_delta", id: id, text: text)]
        case "tool_call", "tool_call_update":
            guard let id = row["toolCallId"]?.string else { throw WorkbenchError.invalid("DSH 工具更新缺少 ID") }
            try validateID(id)
            if let title = row["title"]?.string { toolTitles[id] = String(title.prefix(500)) }
            guard toolTitles.count <= 2000 else { throw WorkbenchError.invalid("DSH 工具调用过多") }
            let text = (row["content"]?.array ?? []).compactMap { $0.object?["content"]?.object }
                .filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }.joined(separator: "\n")
            return [.init("tool", id: id, text: (toolTitles[id] ?? "工具") + "\n" +
                (row["status"]?.string ?? "pending") + (text.isEmpty ? "" : "\n" + String(text.suffix(16000))))]
        default: return [] // Thought chunks are never projected into the user transcript.
        }
    }

    static func completion(_ result: JSONValue, cancelled: Bool, protocolIssue: Bool) -> StructuredCLIEvent {
        let reason = result.object?["stopReason"]?.string
        if !cancelled, !protocolIssue, reason == "end_turn" { return .init("complete") }
        let known = ["cancelled", "max_tokens", "max_turn_requests", "refusal", "end_turn"]
        return .init("error", text: "DSH 本轮未正常结束：" + (cancelled ? "cancelled" : known.contains(reason ?? "") ? reason! : "unknown"))
    }
}
