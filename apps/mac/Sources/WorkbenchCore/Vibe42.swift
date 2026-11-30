import Foundation
import Darwin

public enum V42Effect: String, Codable, Sendable { case read, write, destructive, stream, session }
public enum V42Operation: String, Codable, Sendable {
    case version, capabilities, whoami, resources
    case teamShow = "team.show", teamMembers = "team.members", usage, usageDevices = "usage.devices"
    case workspaceList = "ws.list", workspaceShow = "ws.show", workspaceCreate = "ws.create"
    case agentList = "agent.list", agentStart = "agent.start", agentSend = "agent.send"
    case terminalList = "term.list", terminalStatus = "term.status", terminalWatch = "term.watch", attach = "term.attach"
    public var expectedEffect: V42Effect {
        switch self {
        case .workspaceCreate, .agentStart, .agentSend: return .write
        case .terminalWatch, .attach: return .stream
        default: return .read
        }
    }
    /// --devices is a documented option of usage, not a separate CLI capability.
    public var capabilityName: String { self == .usageDevices ? "usage" : rawValue }
}

public enum V42ReadOnlyReport: String, CaseIterable, Sendable {
    case resources, team, members, usage, deviceUsage
    public var operation: V42Operation {
        switch self { case .resources: return .resources; case .team: return .teamShow; case .members: return .teamMembers; case .usage: return .usage; case .deviceUsage: return .usageDevices }
    }
    public func requireFreshClick(_ confirmedAt: Date, now: Date = Date()) throws {
        guard (0..<30).contains(now.timeIntervalSince(confirmedAt)) else { throw WorkbenchError.permission("只读报告需要新的原生点击确认。") }
    }
}

public struct V42ReleasePolicy: Codable, Sendable {
    public let version: String
    public let sha256: String
    /// Filled only from a reviewed, actually executed version/capability matrix.
    /// No bundled release is enabled merely because its version appears in docs.
    public let allowedCapabilities: [String: V42Effect]
    public init(version: String, sha256: String, allowedCapabilities: [String: V42Effect]) throws {
        guard !version.isEmpty, sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              allowedCapabilities.values.allSatisfy({ $0 != .destructive && $0 != .session }) else { throw WorkbenchError.invalid("V42 trust policy") }
        self.version = version; self.sha256 = sha256; self.allowedCapabilities = allowedCapabilities
    }
}
public struct V42CapabilitySnapshot: Codable, Sendable {
    public let version: String
    public let binarySHA256: String
    public let capabilities: [String: V42Effect]
    public let observedAt: Date
    public func admits(_ operation: V42Operation, policy: V42ReleasePolicy) -> Bool {
        version == policy.version && binarySHA256 == policy.sha256 &&
        capabilities[operation.capabilityName] == operation.expectedEffect && policy.allowedCapabilities[operation.capabilityName] == operation.expectedEffect
    }
}

public enum V42Template {
    public static func workbenchState(_ status: String) -> String {
        ["idle": "ready", "ready": "ready", "starting": "starting", "working": "working", "blocked": "waiting_for_person", "done": "round_complete", "error": "error"][status] ?? "unknown"
    }
    public static func identifier(_ value: String) throws -> String {
        guard !value.isEmpty, value.utf8.count <= 200, !value.hasPrefix("-"), value.range(of: "^[A-Za-z0-9][A-Za-z0-9._ -]*$", options: .regularExpression) != nil else { throw WorkbenchError.invalid("V42 identifier") }
        return value
    }
    public static func terminal(_ value: String, stable: Bool = false) throws -> String {
        let pattern = stable ? "^[a-f0-9]{32}p[0-9]+$" : "^%[0-9]+$"
        guard value.range(of: pattern, options: .regularExpression) != nil else { throw WorkbenchError.invalid("V42 terminal identity") }; return value
    }
    public static func arguments(_ operation: V42Operation, binding: ExecutionBinding? = nil, agent: String? = nil, runID: String? = nil, target: String? = nil, message: String? = nil, key: String? = nil) throws -> [String] {
        var prefix = ["--agent-name", "fde-workbench", "--format", "json"]
        if let profile = binding?.profile { prefix += ["--profile", try identifier(profile)] }
        if let team = binding?.team { prefix += ["--team", try identifier(team)] }
        func computer() throws -> String { guard let value = binding?.computer else { throw WorkbenchError.invalid("Registered computer required") }; return try identifier(value) }
        func workspace() throws -> String { guard let value = binding?.workspace else { throw WorkbenchError.invalid("Registered workspace required") }; return try identifier(value) }
        switch operation {
        case .version: return prefix + ["version"]
        case .capabilities: return prefix + ["capabilities"]
        case .whoami: return prefix + ["whoami"]
        case .resources: return prefix + ["resources"]
        case .teamShow: return prefix + ["team", "show"]
        case .teamMembers: return prefix + ["team", "members"]
        case .usage: return prefix + ["usage"]
        case .usageDevices: return prefix + ["usage", "--devices"]
        case .workspaceList: return prefix + ["ws", "list"]
        case .workspaceShow: return prefix + ["ws", "show", try workspace()]
        case .workspaceCreate: throw WorkbenchError.unavailable("Workspace creation needs a separate registered absolute-path provisioning contract")
        case .agentList: return prefix + ["agent", "list"]
        case .agentStart:
            guard let runID, let agent else { throw WorkbenchError.invalid("Run and agent required") }; try Identifiers.requireUUID7(runID)
            let catalog: [String: String] = ["codex": "codex", "claude": "claude-code"]
            guard let providerAgent = catalog[agent] else { throw WorkbenchError.invalid("Agent is outside approved catalog") }
            return prefix + ["agent", "start", try computer(), "--agent", providerAgent, "--workspace", try workspace(), "--name", "fde-\(runID)", "--key", runID]
        case .agentSend:
            guard let target, let message, let key, !message.isEmpty, message.utf8.count <= 32_768, !message.hasPrefix("-"), !message.contains("\0") else { throw WorkbenchError.invalid("Reviewed brief, terminal and key required") }
            try Identifiers.requireUUID7(key)
            return prefix + ["agent", "send", try computer(), try terminal(target, stable: true), message, "--key", key]
        case .terminalList: return prefix + ["term", "list", try computer(), "--workspace", try workspace()]
        case .terminalStatus:
            guard let target else { throw WorkbenchError.invalid("Pane required") }
            return prefix + ["term", "status", try computer(), try terminal(target)]
        case .terminalWatch: return prefix + ["term", "watch", try computer(), "--workspace", try workspace(), "--timeout", "55"]
        case .attach:
            guard let target else { throw WorkbenchError.invalid("Pane required") }
            return prefix + ["attach", try computer(), try terminal(target)]
        }
    }
}

private final class ProcessOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var overflow = false
    private var lineBuffer = Data()
    private let onLine: (@Sendable (Data) -> Void)?
    init(onLine: (@Sendable (Data) -> Void)? = nil) { self.onLine = onLine }
    func append(_ data: Data) {
        lock.lock()
        if bytes.count + data.count <= 4 * 1_048_576 { bytes.append(data) } else { overflow = true }
        var lines: [Data] = []
        if onLine != nil {
            lineBuffer.append(data)
            while let newline = lineBuffer.firstIndex(of: 10) { lines.append(Data(lineBuffer[..<newline])); lineBuffer.removeSubrange(...newline) }
            if lineBuffer.count > 1_048_576 { overflow = true; lineBuffer.removeAll() }
        }
        lock.unlock()
        for line in lines { onLine?(line) }
    }
    func value() throws -> Data { lock.lock(); defer { lock.unlock() }; guard !overflow else { throw WorkbenchError.unavailable("CLI output limit") }; return bytes }
}
private final class ProcessCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?
    func start(_ process: Process) throws {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { throw CancellationError() }
        try process.run(); self.process = process
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
    func clear() { lock.lock(); process = nil; lock.unlock() }
}

enum ControlledProcess {
    static func environment() -> [String: String] { ["HOME": FileManager.default.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"] }
    static func run(executable: URL, arguments: [String], timeout: TimeInterval = 40, onLine: (@Sendable (Data) -> Void)? = nil) async throws -> Data {
        let cancellation = ProcessCancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            do {
                let bytes = try await Task.detached(priority: .utility) {
                    try runBlocking(executable: executable, arguments: arguments, timeout: timeout, onLine: onLine, cancellation: cancellation)
                }.value
                try Task.checkCancellation()
                return bytes
            } catch { try Task.checkCancellation(); throw error }
        } onCancel: { cancellation.cancel() }
    }
    private static func runBlocking(executable: URL, arguments: [String], timeout: TimeInterval, onLine: (@Sendable (Data) -> Void)?, cancellation: ProcessCancellation) throws -> Data {
            let process = Process(); process.executableURL = executable; process.arguments = arguments; process.environment = environment()
            let out = Pipe(); let err = Pipe(); process.standardOutput = out; process.standardError = err; process.standardInput = FileHandle.nullDevice
            let output = ProcessOutput(onLine: onLine); let errorOutput = ProcessOutput(); let group = DispatchGroup()
            try cancellation.start(process)
            defer { cancellation.clear() }
            for (pipe, storage) in [(out, output), (err, errorOutput)] {
                group.enter(); DispatchQueue.global(qos: .utility).async {
                    defer { group.leave() }
                    while true { let data = pipe.fileHandleForReading.availableData; if data.isEmpty { break }; storage.append(data) }
                }
            }
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + timeout); timer.setEventHandler { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }; timer.resume()
            process.waitUntilExit(); timer.cancel(); group.wait()
            guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw WorkbenchError.unknownOutcome("CLI exited \(process.terminationStatus); reconcile writes before retry") }
            return try output.value()
    }
}

/// Stream transport failure must not skip the independent read-only status check.
/// Cancellation is the only condition that ends the cycle before reconciliation.
enum V42WatchCycle {
    static func run(watch: () async throws -> Void, reconcile: () async throws -> Void, failed: () -> Void) async -> Bool {
        do { try Task.checkCancellation(); try await watch() }
        catch { if Task.isCancelled || error is CancellationError { return false }; failed() }
        guard !Task.isCancelled else { return false }
        do { try await reconcile(); try Task.checkCancellation() }
        catch { if Task.isCancelled || error is CancellationError { return false }; failed() }
        return true
    }
}

private struct V42Attempt: Codable {
    let bindingID: String
    let status: String
    let handle: ExecutionHandle?
}
private final class LastObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Date?
    func record() -> Date { lock.lock(); defer { lock.unlock() }; let now = Date(); time = now; return now }
    func read() -> Date? { lock.lock(); defer { lock.unlock() }; return time }
}

public actor Vibe42Provider: ExecutionProvider {
    private let executable: URL
    private let policy: V42ReleasePolicy
    public let snapshot: V42CapabilitySnapshot
    private let store: DurableStore
    private let linkedV42UserID: String
    private let verifiedTargetFeatures: [String: Set<String>]
    private var bindings: [String: ExecutionBinding] = [:]
    private var attachments: [String: TerminalSession] = [:]

    private init(executable: URL, policy: V42ReleasePolicy, snapshot: V42CapabilitySnapshot, store: DurableStore, linkedV42UserID: String, targetFeatures: [String: Set<String>]) {
        self.executable = executable; self.policy = policy; self.snapshot = snapshot; self.store = store
        self.linkedV42UserID = linkedV42UserID; self.verifiedTargetFeatures = targetFeatures
    }
    public static func connect(policy: V42ReleasePolicy, store: DurableStore, linkedV42UserID: String, verifiedTargetFeatures: [String: Set<String>]) async throws -> Vibe42Provider {
        let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".v42/bin/v42")
        try verifyBinary(executable, policy: policy)
        let versionData = try await ControlledProcess.run(executable: executable, arguments: V42Template.arguments(.version))
        let version = try envelope(versionData).object?["version"]?.string
        guard version == policy.version else { throw WorkbenchError.unavailable("Unvalidated v42 version; integration disabled") }
        try verifyBinary(executable, policy: policy)
        let capabilityData = try await ControlledProcess.run(executable: executable, arguments: V42Template.arguments(.capabilities))
        let data = try envelope(capabilityData)
        guard let entries = data.array ?? data.object?["capabilities"]?.array else { throw WorkbenchError.unavailable("Unrecognized capability catalog schema") }
        var catalog: [String: V42Effect] = [:]
        for entry in entries {
            guard let object = entry.object, let name = object["name"]?.string, let effect = object["effect"]?.string.flatMap(V42Effect.init(rawValue:)) else { throw WorkbenchError.unavailable("Unrecognized capability entry") }
            guard catalog[name] == nil else { throw WorkbenchError.unavailable("Duplicate capability") }; catalog[name] = effect
        }
        let snapshot = V42CapabilitySnapshot(version: policy.version, binarySHA256: policy.sha256, capabilities: catalog, observedAt: Date())
        try store.put(snapshot, namespace: "v42-capabilities", key: policy.version)
        return Vibe42Provider(executable: executable, policy: policy, snapshot: snapshot, store: store, linkedV42UserID: linkedV42UserID, targetFeatures: verifiedTargetFeatures)
    }
    private static func verifyBinary(_ url: URL, policy: V42ReleasePolicy) throws {
        guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().path, FileManager.default.isExecutableFile(atPath: url.path) else { throw WorkbenchError.unavailable("v42 fixed executable path missing or symlinked") }
        var info = stat(); guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o022 == 0, info.st_uid == getuid() else { throw WorkbenchError.permission("v42 ownership/mode rejected") }
        guard try FileDurability.sha256(url) == policy.sha256 else { throw WorkbenchError.permission("v42 binary hash mismatch; integration disabled") }
    }
    private static func envelope(_ bytes: Data) throws -> JSONValue {
        guard let object = try JSONDecoder().decode(JSONValue.self, from: bytes).object, object["ok"] == .bool(true), let data = object["data"] else { throw WorkbenchError.unknownOutcome("CLI did not return a successful JSON envelope") }; return data
    }
    private func call(_ operation: V42Operation, binding: ExecutionBinding? = nil, agent: String? = nil, runID: String? = nil, target: String? = nil, message: String? = nil, key: String? = nil) async throws -> JSONValue {
        guard snapshot.admits(operation, policy: policy) else { throw WorkbenchError.unavailable("Capability/effect not in validated release allowlist") }
        try Self.verifyBinary(executable, policy: policy)
        let arguments = try V42Template.arguments(operation, binding: binding, agent: agent, runID: runID, target: target, message: message, key: key)
        return try Self.envelope(await ControlledProcess.run(executable: executable, arguments: arguments))
    }
    private func verifyIdentity(_ binding: ExecutionBinding) async throws {
        let identity = try await call(.whoami, binding: binding).object
        guard identity?["user_id"]?.string == linkedV42UserID, let team = binding.team, identity?["connection_team_id"]?.string == team else { throw WorkbenchError.permission("Vibe42 identity or team changed; relink required") }
    }
    public func verifiedIdentityReport(binding: ExecutionBinding) async throws -> JSONValue {
        try await verifyIdentity(binding)
        guard let team = binding.team, let profile = binding.profile, let computer = binding.computer else { throw WorkbenchError.invalid("Identity report requires registered team, profile and computer") }
        let features = verifiedTargetFeatures[computer] ?? []
        let capabilities = Set(snapshot.capabilities.filter { policy.allowedCapabilities[$0.key] == $0.value }.keys).union(features)
        return .object(["account": .string(linkedV42UserID), "team": .string(team), "profile": .string(profile), "cli_version": .string(snapshot.version), "executable_sha256": .string(snapshot.binarySHA256), "capabilities": .array(capabilities.sorted().map(JSONValue.string))])
    }
    /// Human-triggered metadata inspection only. Does not read terminal bytes,
    /// mutate Team members or infer that provider access equals business access.
    public func readReport(_ report: V42ReadOnlyReport, binding: ExecutionBinding, confirmedAt: Date) async throws -> JSONValue {
        try report.requireFreshClick(confirmedAt)
        guard snapshot.admits(report.operation, policy: policy) else { throw WorkbenchError.unavailable("该只读命令尚未在版本能力矩阵中获准。") }
        do {
            try await verifyIdentity(binding)
            try report.requireFreshClick(confirmedAt)
            return try await call(report.operation, binding: binding)
        } catch WorkbenchError.unknownOutcome {
            // Read reports never imply an uncertain provider mutation. Do not
            // publish arbitrary stderr or interpret undocumented error fields.
            throw WorkbenchError.unavailable("Vibe42 未返回成功的只读报告。请检查本机登录、当前 Team 与角色权限；usage 需要 Team owner/admin。没有自动登录或重试。")
        }
    }
    public func start(_ execution: AuthorizedExecution) async throws -> ExecutionHandle {
        guard execution.action == .start, execution.run.provider == "vibe42", execution.run.expiresAt > Date(), Date().timeIntervalSince(execution.confirmedAt) < 30,
              let computer = execution.binding.computer, verifiedTargetFeatures[computer]?.contains("agent.view.thread.v1") == true else { throw WorkbenchError.permission("Vibe42 native consent or target capability missing") }
        if let attempt = try store.get(V42Attempt.self, namespace: "v42-start", key: execution.run.id) {
            guard attempt.bindingID == execution.binding.id, ["started", "adopted"].contains(attempt.status), let handle = attempt.handle else { throw WorkbenchError.unknownOutcome("Prior start unknown or closed; reconcile/create a new run") }
            bindings[handle.runID] = execution.binding; return handle
        }
        try await verifyIdentity(execution.binding)
        // Mark uncertain BEFORE spawn; a crash between launch and receipt may have
        // already created a terminal. The stable key is retained for explicit reconciliation.
        try store.put(V42Attempt(bindingID: execution.binding.id, status: "unknown", handle: nil), namespace: "v42-start", key: execution.run.id)
        let response = try await call(.agentStart, binding: execution.binding, agent: execution.run.agent, runID: execution.run.id).object
        guard let terminal = response?["terminal"]?.string, let pane = response?["pane"]?.string else { throw WorkbenchError.unknownOutcome("Start receipt missing terminal identity") }
        _ = try V42Template.terminal(terminal, stable: true); _ = try V42Template.terminal(pane)
        let handle = ExecutionHandle(runID: execution.run.id, provider: "vibe42", terminalID: terminal, pane: pane)
        try store.put(V42Attempt(bindingID: execution.binding.id, status: "started", handle: handle), namespace: "v42-start", key: execution.run.id)
        bindings[handle.runID] = execution.binding
        return handle
    }
    public func sendReviewedBrief(_ handle: ExecutionHandle, text: String, key: String) async throws {
        guard let binding = bindings[handle.runID] else { throw WorkbenchError.permission("Unknown binding") }
        try await verifyIdentity(binding)
        try Identifiers.requireUUID7(key)
        if try store.get(String.self, namespace: "v42-send", key: key) != nil { throw WorkbenchError.unknownOutcome("Brief already attempted; no automatic resend") }
        _ = try V42Template.arguments(.agentSend, binding: binding, target: handle.terminalID, message: text, key: key)
        try store.put("unknown", namespace: "v42-send", key: key)
        let receipt = try await call(.agentSend, binding: binding, target: handle.terminalID, message: text, key: key).object
        guard receipt?["row"] != nil, receipt?["row"] != .null, receipt?["pos"] != nil, receipt?["pos"] != .null else { throw WorkbenchError.unknownOutcome("Text may have reached terminal; do not resend") }
        try store.put("acknowledged", namespace: "v42-send", key: key)
    }
    public func attach(_ handle: ExecutionHandle) async throws -> TerminalSession {
        guard let binding = bindings[handle.runID], snapshot.admits(.attach, policy: policy) else { throw WorkbenchError.unavailable("Attach disabled or binding unavailable") }
        try await verifyIdentity(binding)
        let pane = try await currentPane(handle, binding: binding)
        try Self.verifyBinary(executable, policy: policy)
        let session = try TerminalSession(executable: executable, arguments: V42Template.arguments(.attach, binding: binding, target: pane))
        attachments[handle.runID]?.detach(); attachments[handle.runID] = session
        return session
    }
    private func currentPane(_ handle: ExecutionHandle, binding: ExecutionBinding) async throws -> String {
        let agent = try await currentAgent(handle, binding: binding)
        guard let pane = agent["pane"]?.string else { throw WorkbenchError.unavailable("Live pane unavailable") }
        return try V42Template.terminal(pane)
    }
    private func currentAgent(_ handle: ExecutionHandle, binding: ExecutionBinding) async throws -> [String: JSONValue] {
        let data = try await call(.agentList, binding: binding).object
        guard let agents = data?["agents"]?.array,
              let agent = agents.compactMap(\.object).first(where: { $0["terminal"]?.string == handle.terminalID && ($0["computer_id"]?.string == binding.computer || $0["computer_name"]?.string == binding.computer) }) else { throw WorkbenchError.unavailable("Target offline or terminal identity unavailable") }
        return agent
    }
    public func adopt(_ execution: AuthorizedExecution, terminalID: String) async throws -> ExecutionHandle {
        guard execution.run.provider == "vibe42", execution.run.expiresAt > Date(), Date().timeIntervalSince(execution.confirmedAt) < 30 else { throw WorkbenchError.permission("Adoption requires fresh native confirmation") }
        _ = try V42Template.terminal(terminalID, stable: true)
        try await verifyIdentity(execution.binding)
        let provisional = ExecutionHandle(runID: execution.run.id, provider: "vibe42", terminalID: terminalID, pane: nil)
        let pane = try await currentPane(provisional, binding: execution.binding)
        let handle = ExecutionHandle(runID: execution.run.id, provider: "vibe42", terminalID: terminalID, pane: pane)
        let prior = try store.all(V42Attempt.self, namespace: "v42-start")
        guard !prior.contains(where: { $0.status != "closed" && $0.handle?.terminalID == terminalID && $0.handle?.runID != execution.run.id }) else { throw WorkbenchError.conflict("Terminal already bound; close prior execution before reuse") }
        try store.put(V42Attempt(bindingID: execution.binding.id, status: "adopted", handle: handle), namespace: "v42-start", key: execution.run.id)
        bindings[handle.runID] = execution.binding; return handle
    }
    public func watch(_ handle: ExecutionHandle) throws -> AsyncStream<ExecutionEvent> {
        guard let binding = bindings[handle.runID], snapshot.admits(.terminalWatch, policy: policy) else { throw WorkbenchError.unavailable("Watch not allowed") }
        return AsyncStream(bufferingPolicy: .bufferingNewest(100)) { continuation in
            let lastObservation = LastObservation()
            let task = Task {
                while !Task.isCancelled {
                    let began = Date()
                    let shouldContinue = await V42WatchCycle.run(watch: {
                        try Self.verifyBinary(executable, policy: policy)
                        // A bounded read-only watch never replays a write. Its stream is
                        // parsed locally and restricted to status metadata below.
                        _ = try await ControlledProcess.run(executable: executable, arguments: V42Template.arguments(.terminalWatch, binding: binding), timeout: 60, onLine: { line in
                            guard let event = try? JSONDecoder().decode(JSONValue.self, from: line).object else { return }
                            let type = event["type"]?.string ?? event["event"]?.string
                            guard type == "agent_status" || type == "workspace_changed", event["terminal"]?.string == handle.terminalID else { return }
                            let state = event["status"]?.string ?? "unknown"
                            continuation.yield(ExecutionEvent(state: V42Template.workbenchState(state), terminalID: handle.terminalID, observedAt: lastObservation.record(), needsConfirmation: type == "workspace_changed"))
                        })
                    }, reconcile: {
                        // Reconcile after every bounded watch attempt, including
                        // transport timeout/error; neither implies completion.
                        let agent = try await currentAgent(handle, binding: binding)
                        try Task.checkCancellation()
                        let status = agent["status"]?.string ?? agent["status"]?.object?["state"]?.string ?? "unknown"
                        continuation.yield(ExecutionEvent(state: V42Template.workbenchState(status), terminalID: handle.terminalID, observedAt: lastObservation.record(), needsConfirmation: false))
                    }, failed: {
                        continuation.yield(ExecutionEvent(state: "unknown", terminalID: handle.terminalID, observedAt: lastObservation.read(), needsConfirmation: false))
                    })
                    guard shouldContinue else { break }
                    let delay = max(1, 60 - Date().timeIntervalSince(began))
                    do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                    catch { break }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    public func close(_ handle: ExecutionHandle) throws {
        if let binding = bindings[handle.runID] { try store.put(V42Attempt(bindingID: binding.id, status: "closed", handle: handle), namespace: "v42-start", key: handle.runID) }
        attachments.removeValue(forKey: handle.runID)?.detach(); bindings.removeValue(forKey: handle.runID)
    }
    /// Closing a terminal pane closes only the local attach transport. The remote
    /// run and its durable ownership remain available for later read-only reopen.
    public func detachAttachment(_ handle: ExecutionHandle) {
        attachments.removeValue(forKey: handle.runID)?.detach()
    }
}
