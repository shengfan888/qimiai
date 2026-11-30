import Foundation

public struct LocalCLICapabilities: Codable, Sendable {
    public struct Setting: Codable, Sendable { public var value: String?; public var source: String }
    public struct Model: Codable, Sendable {
        public let id: String
        public let name: String
        /// nil means the CLI did not publish model-specific capabilities.
        /// An empty array means the model explicitly has no effort choices.
        public let efforts: [String]?
        public var defaultEffort: String? = nil
    }
    public let tool: String
    public let installed: Bool
    public var model: Setting
    public var effort: Setting
    public var models: [Model]
    public var efforts: [String]
    public let canSelectModel: Bool
    public let canSelectEffort: Bool
    public let permissions: Bool
    public var notice: String?
    public var canRun: Bool? = nil

    public static func inspect(tool: LocalCLITool, directory: URL?, override: LocalCLIOptions? = nil) async -> Self {
        let executable = try? LocalCLIOptions(tool: tool).executable()
        var result = Self(tool: tool.rawValue, installed: executable != nil,
                          model: .init(source: "cli-default-unresolved"), effort: .init(source: "cli-default-unresolved"), models: [], efforts: [],
                          canSelectModel: tool != .dsh && tool != .shell, canSelectEffort: tool != .dsh && tool != .shell,
                          permissions: tool != .piagent && tool != .shell,
                          notice: "未指定时沿用 CLI 自身配置；可以手动填写模型 ID。")
        switch tool {
        case .claude:
            let configuration = LocalCLIConfiguration.claude(directory: directory)
            result.model = configuration.model; result.effort = configuration.effort
            // Stable CLI aliases follow CLI upgrades and provider mappings. They
            // are selectable names, not a claim about this account's entitlement.
            result.models = ["sonnet", "opus", "haiku", "opusplan"].map { alias in
                let label = alias == "opusplan" ? "Opus 规划 / Sonnet 执行" : alias.capitalized
                let mapped = configuration.aliases[alias].map { "（\($0)）" } ?? ""
                return Model(id: alias, name: label + mapped, efforts: nil)
            }
            var seen = Set(result.models.map(\.id))
            result.models += configuration.extraModels.filter { seen.insert($0.id).inserted }
            result.efforts = ["low", "medium", "high", "xhigh", "max"]
            result.notice = "模型别名随本机 Claude 更新；显示已保存的配置，实际模型与强度由 CLI 结合账号、模型和组织策略确定。"
            if configuration.incomplete { result.notice = "部分 Claude 配置无法读取，已显示其余可读配置；模型别名与推理档位由 CLI 最终确认。" }
        case .codex:
            let configuration = LocalCLIConfiguration.codex()
            result.model = configuration.model; result.effort = configuration.effort
            result.notice = "仅显示可读取的 Codex 用户配置；工作区、账号与组织策略由 CLI 最终确认。"
            if configuration.incomplete { result.notice = "Codex 配置暂时无法解析，仍可继承 CLI 默认值或手动填写模型 ID。" }
        case .piagent:
            result.efforts = ["off", "minimal", "low", "medium", "high", "xhigh", "max"]
            let configuration = LocalCLIConfiguration.pi(directory: directory)
            result.model = configuration.model; result.effort = configuration.effort
            result.notice = (configuration.incomplete ? "部分 Pi 配置无法读取。" : "显示可读取的 Pi 本机配置。") + "项目配置是否采用由 Pi 工作区信任决定；可填写 provider/model，强度由所选模型确认。"
        case .antigravity:
            let configuration = LocalCLIConfiguration.antigravity()
            result.model = configuration.model
            result.notice = (configuration.model.value == nil ? "尚未读到 Antigravity 模型默认值。" : "已读取 Antigravity 本机模型配置。") + "模型目录与对应强度请以本机 agy models 为准，可手动填写模型 ID。"
        case .dsh:
            result.canRun = executable != nil
            result.notice = "使用 DSH 官方 ACP 通道。创建会话后读取其模型与推理选项，未设置时沿用本机配置；权限模式不是额外沙箱。"
        case .shell: result.notice = nil
        }
        if tool == .codex, let executable {
            do {
                let metadata = try await CodexMetadataReader.read(executable: executable, directory: directory ?? FileManager.default.homeDirectoryForCurrentUser)
                result = parseCodex(config: metadata.config, catalog: metadata.catalog, installed: true)
                if metadata.catalogUnavailable { result.notice = "已读取 Codex 当前配置，模型目录暂时不可用；可手动填写模型 ID。" }
            } catch { result.notice = "Codex 未及时返回配置，已显示可读取的用户配置；可手动填写模型 ID。" }
        }
        if let override, !override.model.isEmpty { result.model = .init(value: override.model, source: "conversation") }
        if let override, !override.effort.isEmpty { result.effort = .init(value: override.effort, source: "conversation") }
        return result
    }

    public static func dshSession(_ metadata: DSHACPSessionMetadata) -> Self {
        let model = metadata.configOptions.first { $0.id == "model" }
        let effort = metadata.configOptions.first { $0.id == "reasoning_effort" }
        return Self(tool: "dsh", installed: true, model: .init(value: model?.currentValue, source: "dsh-acp-session"),
            effort: .init(value: effort?.currentValue, source: "dsh-acp-session"),
            models: metadata.models.map { Model(id: $0.value, name: $0.name, efforts: nil) },
            efforts: metadata.efforts.map(\.value), canSelectModel: !metadata.models.isEmpty,
            canSelectEffort: !metadata.efforts.isEmpty, permissions: true,
            notice: "选项来自当前 DSH 会话；切换模型后重新读取强度。完全访问仅控制 ACP 的确认请求，不是额外沙箱。", canRun: true)
    }

    /// Only allowlisted metadata crosses the native bridge; config contents and paths never do.
    public static func parseCodex(config: JSONValue, catalog: JSONValue, installed: Bool) -> Self {
        let values = config.object?["config"]?.object ?? [:]
        func setting(_ key: String) -> Setting {
            let value = key == "model" ? LocalCLIConfiguration.text(values[key]?.string) : LocalCLIConfiguration.effort(values[key]?.string)
            return .init(value: value, source: value == nil ? "cli-default-unresolved" : "codex-config-read")
        }
        var seen: Set<String> = []
        let models = (catalog.object?["data"]?.array ?? []).prefix(200).compactMap { row -> Model? in
            guard let item = row.object, let id = LocalCLIConfiguration.text(item["model"]?.string ?? item["id"]?.string),
                  seen.insert(id).inserted else { return nil }
            let name = LocalCLIConfiguration.text(item["displayName"]?.string, limit: 512) ?? id
            let efforts = (item["supportedReasoningEfforts"]?.array ?? []).prefix(40).compactMap { LocalCLIConfiguration.effort($0.object?["reasoningEffort"]?.string) }
            let defaultEffort = LocalCLIConfiguration.effort(item["defaultReasoningEffort"]?.string)
            return Model(id: id, name: name, efforts: efforts, defaultEffort: defaultEffort.flatMap { efforts.contains($0) ? $0 : nil })
        }
        var seenEfforts: Set<String> = []
        return Self(tool: "codex", installed: installed, model: setting("model"), effort: setting("model_reasoning_effort"), models: models,
                    efforts: models.flatMap { $0.efforts ?? [] }.filter { seenEfforts.insert($0).inserted },
                    canSelectModel: true, canSelectEffort: true, permissions: true,
                    notice: catalog.object?["nextCursor"]?.string == nil ? nil : "模型目录仅显示前 200 项；可手动填写模型 ID。")
    }
}

enum CodexMetadataReader {
    struct Metadata: Sendable { let config: JSONValue; let catalog: JSONValue; var catalogUnavailable = false }
    static func read(executable: URL, directory: URL) async throws -> Metadata {
        let environment = LocalCLIOptions.launchEnvironment()
        let process = try StructuredProcess(executable: executable, arguments: ["app-server"], directory: directory, environment: environment)
        let timeout = Task { try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { await process.terminateAndWait() } }
        defer { timeout.cancel() }
        DispatchQueue.global(qos: .utility).async { while !(process.errorOutput.availableData).isEmpty {} }
        return try await withTaskCancellationHandler(operation: {
            do {
                let metadata = try await Task.detached { () throws -> Metadata in
                    var pending = Data(); var received = 0
                    func send(_ value: JSONValue) throws { try process.input.write(contentsOf: JSONEncoder().encode(value) + Data([10])) }
                    func response(_ id: Int64) throws -> JSONValue {
                        while true {
                            while let newline = pending.firstIndex(of: 10) {
                                let line = Data(pending[..<newline]); pending.removeSubrange(...newline)
                                guard !line.isEmpty else { continue }
                                let event = try JSONDecoder().decode(JSONValue.self, from: line)
                                if event.object?["id"]?.integer == id {
                                    guard let result = event.object?["result"] else { throw WorkbenchError.unavailable("CLI metadata request rejected") }
                                    return result
                                }
                                // This metadata-only client must never answer approval or tool requests.
                                if event.object?["method"] != nil && event.object?["id"] != nil { throw WorkbenchError.permission("Unexpected CLI request") }
                            }
                            // read(upToCount:) waits to fill its requested buffer on
                            // macOS pipes. JSON-RPC peers wait for our next request,
                            // so use a read that returns the currently available bytes.
                            let bytes = process.output.availableData
                            guard !bytes.isEmpty else { throw WorkbenchError.unavailable("CLI metadata unavailable") }
                            received += bytes.count; pending.append(bytes)
                            guard received <= 4 * 1024 * 1024, pending.count <= 2 * 1024 * 1024 else { throw WorkbenchError.invalid("CLI metadata limit") }
                        }
                    }
                    try send(.object(["id": .integer(1), "method": .string("initialize"), "params": .object(["clientInfo": .object(["name": .string("fde-workbench-metadata"), "version": .string("1")]), "capabilities": .object(["experimentalApi": .bool(false)])])]))
                    _ = try response(1)
                    try send(.object(["method": .string("initialized"), "params": .object([:])]))
                    try send(.object(["id": .integer(2), "method": .string("config/read"), "params": .object(["cwd": .string(directory.path), "includeLayers": .bool(false)])]))
                    let config = try response(2)
                    try send(.object(["id": .integer(3), "method": .string("model/list"), "params": .object(["limit": .integer(200), "includeHidden": .bool(false)])]))
                    do { return Metadata(config: config, catalog: try response(3)) }
                    catch { return Metadata(config: config, catalog: .object([:]), catalogUnavailable: true) }
                }.value
                await process.terminateAndWait(); return metadata
            } catch { await process.terminateAndWait(); throw error }
        }, onCancel: { process.stop() })
    }
}
