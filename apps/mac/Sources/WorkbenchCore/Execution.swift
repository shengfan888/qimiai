import Foundation
import CWorkbench
import Darwin

public struct ExecutionRun: Codable, Sendable {
    public let id: String
    public let projectID: String
    public let taskID: String
    public let ownerID: String
    public let deviceID: String?
    public let bindingID: String
    public let provider: String
    public let agent: String
    public let state: String
    public let expiresAt: Date
    public let revision: Int
    public let terminalID: String?
    public let needsConfirmation: Bool
    enum CodingKeys: String, CodingKey {
        case id, provider, agent, state, revision
        case projectID = "project_id", taskID = "task_id", ownerID = "owner_id", deviceID = "device_id", bindingID = "binding_id", expiresAt = "expires_at", terminalID = "terminal_id", needsConfirmation = "needs_confirmation"
    }
}

public struct ExecutionBinding: Codable, Sendable, Equatable {
    public let id: String
    public let projectID: String
    public let provider: String
    public let computer: String?
    public let workspace: String?
    public let repositoryRemote: String
    public let profile: String?
    public let team: String?
    enum CodingKeys: String, CodingKey { case id, provider, computer, workspace, profile, team; case projectID = "project_id", repositoryRemote = "repository_remote" }
}

public struct ExecutionObservation: Encodable, Sendable {
    public let state: String
    public let terminalID: String?
    public let observedAt: String
    public let workspaceChanged: Bool
    public init(state: String, terminalID: String?, observedAt: Date = Date(), workspaceChanged: Bool = false) throws {
        guard ["starting", "ready", "working", "waiting_for_person", "round_complete", "error", "unknown", "ended"].contains(state) else { throw WorkbenchError.invalid("Execution state") }
        self.state = state; self.terminalID = terminalID; self.observedAt = ISO8601DateFormatter().string(from: observedAt); self.workspaceChanged = workspaceChanged
    }
    enum CodingKeys: String, CodingKey { case state; case terminalID = "terminal_id", workspaceChanged = "workspace_changed" }
}

public enum ExecutionAction: String, Codable, Sendable { case start, open }
public struct ExecutionIntent: Sendable, Equatable {
    public let runID: String
    public let action: ExecutionAction
    public static func deepLink(_ url: URL) throws -> Self {
        guard url.scheme == "fdewb", url.host == "execution", url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { throw WorkbenchError.invalid("Execution deep link") }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2, let action = ExecutionAction(rawValue: String(parts[1])), url.path == "/\(parts[0])/\(parts[1])" else { throw WorkbenchError.invalid("Execution deep link path") }
        let runID = String(parts[0]); try Identifiers.requireUUID7(runID)
        return Self(runID: runID, action: action)
    }
    public static func webMessage(runID: String, action: ExecutionAction, sourceOrigin: URL, allowedOrigin: URL, isTopFrame: Bool, development: Bool = false) throws -> Self {
        let policy = try DesktopOriginPolicy(origin: allowedOrigin, development: development)
        guard isTopFrame, policy.allows(sourceOrigin) else { throw WorkbenchError.permission("Untrusted intent origin/frame") }
        try Identifiers.requireUUID7(runID); return Self(runID: runID, action: action)
    }
    private static func origin(_ url: URL) -> String { "\(url.scheme ?? "")://\(url.host ?? ""):\(url.port ?? (url.scheme == "https" ? 443 : 80))" }
}

public struct ValidatedExecution: Sendable {
    public let run: ExecutionRun
    public let binding: ExecutionBinding
    public let action: ExecutionAction
    fileprivate let verifiedAt: Date
}
public struct AuthorizedExecution: Sendable {
    public let run: ExecutionRun
    public let binding: ExecutionBinding
    public let action: ExecutionAction
    let confirmedAt: Date
}
public enum ExecutionAuthorization {
    /// The server independently rechecks project policy, actor/device and expiry.
    /// This layer repeats identity/binding checks before presenting native consent.
    public static func resolve(_ intent: ExecutionIntent, client: BackendClient, accountID: String, deviceID: String, now: Date = Date()) async throws -> ValidatedExecution {
        let run = try await client.execution(runID: intent.runID)
        let binding = try await client.binding(id: run.bindingID)
        guard run.id == intent.runID, run.ownerID == accountID, run.deviceID == deviceID,
              (intent.action != .start || run.expiresAt > now), binding.id == run.bindingID, binding.projectID == run.projectID,
              binding.provider == run.provider else { throw WorkbenchError.permission("Execution ownership, device, binding or expiry mismatch") }
        let allowed = intent.action == .start ? ["pending_start"] : ["ready", "starting", "working", "waiting_for_person", "round_complete", "unknown"]
        guard allowed.contains(run.state) else { throw WorkbenchError.conflict("Execution state cannot accept intent") }
        return ValidatedExecution(run: run, binding: binding, action: intent.action, verifiedAt: now)
    }
    /// Call exclusively from a trusted native action handler after the person has
    /// reviewed the server-fetched task, target and action. No JS bool is accepted.
    public static func confirmFromNativeHost(_ validated: ValidatedExecution, now: Date = Date()) throws -> AuthorizedExecution {
        guard now.timeIntervalSince(validated.verifiedAt) >= 0, now.timeIntervalSince(validated.verifiedAt) < 30, validated.action != .start || validated.run.expiresAt > now else { throw WorkbenchError.permission("Intent verification expired; fetch again") }
        return AuthorizedExecution(run: validated.run, binding: validated.binding, action: validated.action, confirmedAt: now)
    }
}

public struct ExecutionHandle: Codable, Sendable, Equatable {
    public let runID: String
    public let provider: String
    public let terminalID: String
    public let pane: String?
}
public struct ExecutionEvent: Sendable, Equatable {
    public let state: String
    public let terminalID: String?
    public let observedAt: Date?
    public let needsConfirmation: Bool
}

public protocol ExecutionProvider: Sendable {
    func start(_ execution: AuthorizedExecution) async throws -> ExecutionHandle
    func attach(_ handle: ExecutionHandle) async throws -> TerminalSession
    func watch(_ handle: ExecutionHandle) async throws -> AsyncStream<ExecutionEvent>
    func adopt(_ execution: AuthorizedExecution, terminalID: String) async throws -> ExecutionHandle
    /// Detaches local transport; never kills a remote terminal or approves a prompt.
    func close(_ handle: ExecutionHandle) async throws
}

public final class TerminalSession: @unchecked Sendable {
    public let bytes: AsyncThrowingStream<Data, Error>
    private let lock = NSLock()
    private var master: Int32
    private let pid: pid_t
    private var childExited = false
    private var source: DispatchSourceRead?
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private let queue = DispatchQueue(label: "fde.pty.bytes")
    public init(executable: URL, arguments: [String], directory: URL? = nil) throws {
        var descriptor: Int32 = -1
        let allArguments = [executable.path] + arguments
        let strings = allArguments.map { strdup($0) }; defer { strings.forEach { free($0) } }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let environmentStrings: [String] = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=\(home)", "TERM=xterm-256color", "LANG=en_US.UTF-8"]
        let env = environmentStrings.map { strdup($0) }
        defer { env.forEach { free($0) } }
        var argv = strings + [nil]; var envp = env + [nil]
        let child = argv.withUnsafeMutableBufferPointer { args in envp.withUnsafeMutableBufferPointer { environment in
            if let directory { return fde_spawn_pty(executable.path, args.baseAddress!, environment.baseAddress!, directory.path, &descriptor, 120, 35) }
            return fde_spawn_pty(executable.path, args.baseAddress!, environment.baseAddress!, nil, &descriptor, 120, 35)
        } }
        guard child > 0 else { throw WorkbenchError.io("spawn PTY", errno) }
        master = descriptor; pid = child
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var streamContinuation: AsyncThrowingStream<Data, Error>.Continuation?
        bytes = AsyncThrowingStream(bufferingPolicy: .bufferingOldest(256)) { streamContinuation = $0 }
        continuation = streamContinuation
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.resume(); self.source = source
        continuation?.onTermination = { [weak self] _ in self?.detach() }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var status: Int32 = 0
            while waitpid(child, &status, 0) < 0 && errno == EINTR {}
            guard let self else { return }
            self.lock.lock(); self.childExited = true; self.lock.unlock()
            self.queue.async {
                while self.readAvailable() {}
                self.finish()
            }
        }
    }
    public func write(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        guard master >= 0 else { throw WorkbenchError.unavailable("PTY detached") }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(master, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw WorkbenchError.io("PTY write", errno) }; offset += n
            }
        }
    }
    public func resize(columns: UInt16, rows: UInt16) throws {
        guard columns > 0, rows > 0 else { throw WorkbenchError.invalid("PTY size") }
        lock.lock(); defer { lock.unlock() }
        guard master >= 0, fde_resize_pty(master, columns, rows) == 0 else { throw WorkbenchError.io("PTY resize", errno) }
    }
    @discardableResult private func readAvailable() -> Bool {
        lock.lock()
        guard master >= 0 else { lock.unlock(); return false }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let n = read(master, &buffer, buffer.count)
        let readError = errno; let continuation = continuation
        lock.unlock()
        if n > 0 {
            if case .dropped = continuation?.yield(Data(buffer.prefix(n))) { continuation?.finish(throwing: WorkbenchError.unavailable("Terminal consumer too slow; byte stream interrupted")) }
        } else if n == 0 || (n < 0 && readError != EINTR && readError != EAGAIN) { continuation?.finish() }
        return n > 0
    }
    private func finish() { lock.lock(); let continuation = continuation; lock.unlock(); continuation?.finish() }
    public func detach() {
        lock.lock()
        let fd = master; master = -1
        let source = source; self.source = nil
        let continuation = continuation; self.continuation = nil
        let childExited = childExited
        lock.unlock()
        if fd >= 0 {
            // Terminate only the local attach process. Closing v42 stdin would send
            // Ctrl+D to the remote shell, so terminate before closing this PTY.
            if !childExited { kill(pid, SIGTERM) }
            source?.cancel(); Darwin.close(fd)
        }
        continuation?.finish()
    }
    deinit { detach() }
}

public actor LocalPtyProvider: ExecutionProvider {
    private let repository: URL
    private var sessions: [String: TerminalSession] = [:]
    private var handles: [String: ExecutionHandle] = [:]
    public init(repository: URL) throws {
        let canonical = repository.standardizedFileURL.resolvingSymlinksInPath()
        guard canonical.path == repository.standardizedFileURL.path,
              FileManager.default.fileExists(atPath: canonical.appendingPathComponent(".git").path) else { throw WorkbenchError.invalid("Local fallback requires an explicitly bound repository root") }
        self.repository = canonical
    }
    public func start(_ execution: AuthorizedExecution) async throws -> ExecutionHandle {
        guard execution.action == .start, execution.run.provider == "local_pty", execution.run.expiresAt > Date(), Date().timeIntervalSince(execution.confirmedAt) < 30 else { throw WorkbenchError.permission("Native consent or local provider missing") }
        if let handle = handles[execution.run.id] { return handle }
        let gitRoot = try await ControlledProcess.run(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", repository.path, "rev-parse", "--show-toplevel"])
        let rootPath = String(decoding: gitRoot, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().path == repository.path else { throw WorkbenchError.permission("Local Git root differs from the bound directory") }
        let remote = try await ControlledProcess.run(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", repository.path, "config", "--get", "remote.origin.url"])
        guard String(decoding: remote, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == execution.binding.repositoryRemote else { throw WorkbenchError.permission("Repository remote differs from server binding") }
        if let handle = handles[execution.run.id] { return handle }
        let handle = ExecutionHandle(runID: execution.run.id, provider: "local_pty", terminalID: Identifiers.uuid7(), pane: nil)
        guard let tool = LocalCLITool(rawValue: execution.run.agent) else { throw WorkbenchError.invalid("Unsupported local CLI") }
        let options = LocalCLIOptions(tool: tool)
        let session = try TerminalSession(executable: options.executable(), arguments: options.arguments(conversationID: execution.run.id), directory: repository)
        sessions[handle.terminalID] = session; handles[handle.runID] = handle
        return handle
    }
    public func attach(_ handle: ExecutionHandle) throws -> TerminalSession {
        guard let session = sessions[handle.terminalID], handles[handle.runID] == handle else { throw WorkbenchError.unavailable("Local PTY is not live; do not infer completion") }; return session
    }
    public func watch(_ handle: ExecutionHandle) throws -> AsyncStream<ExecutionEvent> {
        _ = try attach(handle)
        return AsyncStream { continuation in
            continuation.yield(ExecutionEvent(state: "unknown", terminalID: handle.terminalID, observedAt: Date(), needsConfirmation: false))
            // Shell liveness does not establish coding-agent or task completion.
            continuation.finish()
        }
    }
    public func adopt(_ execution: AuthorizedExecution, terminalID: String) throws -> ExecutionHandle {
        guard execution.run.provider == "local_pty", execution.run.expiresAt > Date(), Date().timeIntervalSince(execution.confirmedAt) < 30, sessions[terminalID] != nil, !handles.values.contains(where: { $0.terminalID == terminalID && $0.runID != execution.run.id }) else { throw WorkbenchError.conflict("Local PTY unavailable or already bound") }
        let handle = ExecutionHandle(runID: execution.run.id, provider: "local_pty", terminalID: terminalID, pane: nil)
        handles[execution.run.id] = handle; return handle
    }
    public func close(_ handle: ExecutionHandle) { sessions.removeValue(forKey: handle.terminalID)?.detach(); handles.removeValue(forKey: handle.runID) }
}
