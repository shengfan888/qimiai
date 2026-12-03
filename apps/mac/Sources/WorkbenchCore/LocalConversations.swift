import Foundation

public enum LocalCLITool: String, CaseIterable, Codable, Sendable, Identifiable {
    case claude, codex, antigravity, dsh, piagent, shell
    public var id: String { rawValue }
    public var title: String { switch self { case .claude: return "Claude Code"; case .codex: return "Codex"; case .antigravity: return "Antigravity"; case .dsh: return "DSH"; case .piagent: return "Pi Agent"; case .shell: return "Shell" } }
    public var executableName: String { switch self { case .antigravity: return "agy"; case .piagent: return "pi"; default: return rawValue } }
}

/// Native-only launch options. Web execution messages never supply an executable,
/// argument list, working directory or permission flag.
public struct LocalCLIOptions: Codable, Equatable, Sendable {
    public var tool: LocalCLITool
    public var model: String
    public var effort: String
    public var fullAccess: Bool
    public init(tool: LocalCLITool, model: String = "", effort: String = "", fullAccess: Bool = true) {
        self.tool = tool; self.model = model; self.effort = effort; self.fullAccess = fullAccess
    }
    public func arguments(conversationID: String, resumeID: String? = nil, resumePicker: Bool = false) throws -> [String] {
        let levels = tool == .piagent ? ["off", "minimal", "low", "medium", "high", "xhigh", "max"] : tool == .codex ? ["low", "medium", "high", "xhigh"] : ["low", "medium", "high", "xhigh", "max"]
        // Codex advertises reasoning-effort tokens dynamically through model/list.
        // Restrict syntax rather than freezing a model-dependent catalog here.
        let validEffort = effort.isEmpty || (tool == .dsh ? effort.utf8.count <= 200 && !effort.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) : tool == .codex ? effort.range(of: "^[a-z][a-z0-9_-]{0,39}$", options: .regularExpression) != nil : levels.contains(effort))
        guard UUID(uuidString: conversationID) != nil, model.utf8.count <= 200,
              !model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              validEffort else { throw WorkbenchError.invalid("CLI model, effort or session ID is invalid") }
        if let resumeID, resumeID.range(of: "^[A-Za-z0-9._:-]{1,200}$", options: .regularExpression) == nil { throw WorkbenchError.invalid("Provider session ID is invalid") }
        switch tool {
        case .shell:
            guard resumeID == nil, !resumePicker else { throw WorkbenchError.unavailable("Shell does not support conversation resume") }
            return ["-l"]
        case .claude:
            var result = resumeID.map { ["--resume", $0] } ?? ["--session-id", conversationID]
            result += claudeEffortArguments
            if !model.isEmpty { result += ["--model", model] }
            result += fullAccess ? ["--dangerously-skip-permissions"] : ["--permission-mode", "manual"]
            return result
        case .codex:
            var result: [String] = resumeID.map { ["resume", $0] } ?? (resumePicker ? ["resume"] : [])
            result += ["--no-alt-screen"]
            if !effort.isEmpty { result += ["-c", "model_reasoning_effort=\"\(effort)\""] }
            if !model.isEmpty { result += ["--model", model] }
            result += fullAccess ? ["--dangerously-bypass-approvals-and-sandbox"] : ["--sandbox", "workspace-write", "--ask-for-approval", "on-request"]
            return result
        case .antigravity:
            var args: [String] = resumeID.map { ["--conversation", $0] } ?? []
            if !model.isEmpty { args += ["--model", model] }
            if !effort.isEmpty { args += ["--effort", effort] }
            if fullAccess { args += ["--dangerously-skip-permissions"] }
            return args
        case .dsh:
            return ["--profile", "tui"] + (resumeID.map { ["--resume", $0] } ?? [])
        case .piagent:
            var args = ["--session-id", resumeID ?? conversationID]
            if !effort.isEmpty { args += ["--thinking", effort] }
            if !model.isEmpty { args += ["--model", model] }
            return args
        }
    }
    public func executable() throws -> URL {
        if tool == .shell { return URL(fileURLWithPath: "/bin/zsh") }
        let manager = FileManager.default
        let directories = Self.searchDirectories
        guard let file = directories.map({ URL(fileURLWithPath: $0).appendingPathComponent(tool.executableName) }).first(where: { manager.isExecutableFile(atPath: $0.path) }) else {
            throw WorkbenchError.unavailable("未找到 \(tool.title)。请先安装并在本机完成登录；不会改为启动 Shell。")
        }
        return file
    }
    public static var searchDirectories: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init) + [
            home + "/.local/bin",
            home + "/.antigravity/bin",
            home + "/.bun/bin",
            home + "/.volta/bin",
            home + "/.npm-global/bin",
            home + "/Library/pnpm",
            home + "/.mise/shims",
            home + "/.asdf/shims",
            "/Applications/Antigravity.app/Contents/Resources/app/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        var seen: Set<String> = []
        return candidates.filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }

    // Keep capability inspection and the launched CLI on the same configuration roots.
    // Credentials and unrelated application environment are never copied or bridged.
    public static func launchEnvironment(inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let keys = [
            "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "SHELL", "TERM",
            "CODEX_HOME", "CLAUDE_CONFIG_DIR", "PI_CODING_AGENT_DIR", "DSH_HOME",
            "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME",
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
            "http_proxy", "https_proxy", "all_proxy", "no_proxy", "SSL_CERT_FILE",
        ] + claudeModelEnvironmentKeys
        var environment = inherited.filter { keys.contains($0.key) }
        environment["PATH"] = searchDirectories.joined(separator: ":")
        return environment
    }

    static let claudeModelEnvironmentKeys = ["ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_MODEL", "CLAUDE_CODE_EFFORT_LEVEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL", "ANTHROPIC_CUSTOM_MODEL_OPTION", "ANTHROPIC_CUSTOM_MODEL_OPTION_NAME"]

    var claudeEffortArguments: [String] {
        guard !effort.isEmpty else { return [] }
        // Claude's effort environment variable outranks --effort, including an env
        // entry in settings.json. A session-only settings overlay makes the user's
        // explicit choice effective without modifying any CLI configuration file.
        return ["--effort", effort, "--settings", "{\"env\":{\"CLAUDE_CODE_EFFORT_LEVEL\":\"\(effort)\"}}"]
    }
}

public enum ConversationState: String, Codable, Sendable { case running, interrupted, stopped }

public struct LocalConversation: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var tool: String
    public var workspace: String
    public var projectID: String?
    public var runIDs: [String]
    public var options: LocalCLIOptions?
    public var providerSessionID: String?
    public var state: ConversationState
    public var archived: Bool
    public var roleName: String?
    public var instructions: String?
    public var context: SessionRoleContext?
    public var lastContextDigest: String?
    /// Existing workbench chats retain their sync policy. Explicitly opened
    /// external CLI history starts local-only until the user enables its copy.
    public var cloudSyncEnabled: Bool?
    public var nativeHistoryImport: Bool?
    public let createdAt: Date
    public var updatedAt: Date
    public init(id: String = Identifiers.uuid7(), title: String, tool: String, workspace: String, projectID: String? = nil, runID: String? = nil, options: LocalCLIOptions? = nil, providerSessionID: String? = nil) {
        self.id = id; self.title = title; self.tool = tool; self.workspace = workspace; self.projectID = projectID
        runIDs = runID.map { [$0] } ?? []; self.options = options; self.providerSessionID = providerSessionID
        state = .running; archived = false; createdAt = Date(); updatedAt = createdAt
    }
}

/// Local history is scoped by both signed-in account and device. Anonymous local
/// sessions have a separate installation scope; no transcript is sent to the API.
public final class ConversationCatalog: @unchecked Sendable {
    public static let transcriptLimit = 4 * 1_024 * 1_024
    public let namespace: String
    public let accountID: String?
    public let scopeID: String
    public let store: DurableStore
    public init(store: DurableStore, accountID: String?, deviceID: String, recoverInterrupted: Bool = true) throws {
        guard !deviceID.isEmpty else { throw WorkbenchError.invalid("Conversation device scope is required") }
        self.store = store
        self.accountID = accountID
        self.scopeID = deviceID
        let scope = try JSONEncoder().encode([accountID ?? "local", deviceID]).base64EncodedString()
        namespace = "conversations:" + scope
        if recoverInterrupted {
            for var record in try all() where record.state == .running {
                record.state = .interrupted; try save(record)
            }
        }
    }
    /// Non-destructively copy conversations from prior device-bound namespaces of the
    /// same signed-in account into this stable installation-bound catalog so re-login
    /// never hides local history.
    @discardableResult
    public func migrateAccountScopes() throws -> Int {
        guard let accountID, !accountID.isEmpty else { return 0 }
        let existingIDs = Set((try all()).map(\.id))
        var migrated = 0
        for candidate in try store.documentNamespaces(prefix: "conversations:") {
            guard candidate != namespace, !candidate.hasSuffix(":messages"), !candidate.hasSuffix(":transcripts") else { continue }
            let isNativeImport = candidate.hasSuffix(":native-history")
            let rootNamespace = isNativeImport ? String(candidate.dropLast(":native-history".count)) : candidate
            guard rootNamespace != namespace else { continue }
            let encoded = String(rootNamespace.dropFirst("conversations:".count))
            guard let raw = Data(base64Encoded: encoded),
                  let pair = try? JSONDecoder().decode([String].self, from: raw),
                  pair.count == 2, pair[0] == accountID, pair[1] != scopeID else { continue }
            for var item in try store.all(LocalConversation.self, namespace: candidate) where !existingIDs.contains(item.id) {
                if item.state == .running { item.state = .interrupted }
                let targetNS = storageNamespace(item)
                try store.transaction {
                    try store.put(item, namespace: targetNS, key: item.id)
                    if let messages = try store.get(Data.self, namespace: candidate + ":messages", key: item.id) {
                        try store.put(messages, namespace: targetNS + ":messages", key: item.id)
                    }
                    if let transcript = try store.get(Data.self, namespace: candidate + ":transcripts", key: item.id) {
                        try store.put(transcript, namespace: targetNS + ":transcripts", key: item.id)
                    }
                }
                migrated += 1
            }
        }
        return migrated
    }
    public func all() throws -> [LocalConversation] {
        let original = try store.all(LocalConversation.self, namespace: namespace)
        let imported = try store.all(LocalConversation.self, namespace: namespace + ":native-history")
        return (original + imported).sorted { $0.updatedAt > $1.updatedAt }
    }
    private func storageNamespace(_ value: LocalConversation) -> String {
        // Older clients do not understand cloudSyncEnabled. Keep externally
        // imported history outside the namespace they automatically upload.
        namespace + (value.nativeHistoryImport == true ? ":native-history" : "")
    }
    public func save(_ value: LocalConversation) throws {
        try Identifiers.requireUUID7(value.id)
        guard !value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.title.utf8.count <= 512 else { throw WorkbenchError.invalid("会话名称需为 1–512 字节。") }
        if let existing = try record(value.id), storageNamespace(existing) != storageNamespace(value) {
            throw WorkbenchError.conflict("不能改变历史来源的本机保存范围")
        }
        var record = value; record.updatedAt = Date()
        try store.put(record, namespace: storageNamespace(record), key: record.id)
    }
    public func record(_ id: String) throws -> LocalConversation? {
        try store.get(LocalConversation.self, namespace: namespace, key: id) ?? store.get(LocalConversation.self, namespace: namespace + ":native-history", key: id)
    }
    public func save(_ value: LocalConversation, messages: Data) throws {
        try store.transaction {
            try save(value)
            try saveMessageData(messages, id: value.id)
        }
    }
    public func messageData(_ id: String) throws -> Data? {
        guard let value = try record(id) else { return nil }
        return try store.get(Data.self, namespace: storageNamespace(value) + ":messages", key: id)
    }
    public func saveMessageData(_ data: Data, id: String) throws {
        guard let value = try record(id) else { throw WorkbenchError.invalid("会话不属于当前账号") }
        try store.put(data, namespace: storageNamespace(value) + ":messages", key: id)
    }
    public func transcript(_ id: String) throws -> Data {
        guard let value = try record(id) else { return Data() }
        return try store.get(Data.self, namespace: storageNamespace(value) + ":transcripts", key: id) ?? Data()
    }
    public func saveTranscript(_ data: Data, id: String) throws {
        guard let value = try record(id) else { throw WorkbenchError.invalid("Conversation does not belong to this scope") }
        try store.put(Data(data.suffix(Self.transcriptLimit)), namespace: storageNamespace(value) + ":transcripts", key: id)
    }
}
