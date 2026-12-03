import Foundation

public struct CLIInstallStatus: Codable, Equatable, Sendable {
    public let tool: String
    public var state: String // "installed", "missing", "installing", "failed"
    public var message: String?
    public var command: String
    public init(tool: String, state: String, message: String? = nil, command: String) {
        self.tool = tool
        self.state = state
        self.message = message
        self.command = command
    }
}

/// Manages official, non-blocking background installation for missing agent CLIs.
public actor CLIInstaller {
    public static let managedTools: [LocalCLITool] = [.claude, .codex, .antigravity, .dsh, .piagent]

    private var states: [LocalCLITool: CLIInstallStatus] = [:]
    private var activeTasks: [LocalCLITool: Task<CLIInstallStatus, Never>] = [:]
    private var backgroundSweep: Task<Void, Never>?
    private var onChanged: (@Sendable () -> Void)?

    public init() {}

    public func setObserver(_ observer: (@Sendable () -> Void)?) {
        onChanged = observer
    }

    public static func installCommand(for tool: LocalCLITool) -> String {
        switch tool {
        case .claude:
            return "curl -fsSL https://claude.ai/install.sh | bash"
        case .codex:
            return "npm install -g @openai/codex"
        case .antigravity:
            return "curl -fsSL https://antigravity.google/cli/install.sh | bash"
        case .dsh:
            return "npm install -g @deepseek-ai/dsh"
        case .piagent:
            return "npm install -g --ignore-scripts @earendil-works/pi-coding-agent"
        case .shell:
            return ""
        }
    }

    public static func isInstalled(_ tool: LocalCLITool) -> Bool {
        (try? LocalCLIOptions(tool: tool).executable()) != nil
    }

    public func status(for tool: LocalCLITool) -> CLIInstallStatus {
        if activeTasks[tool] != nil, let current = states[tool] {
            return current
        }
        if Self.isInstalled(tool) {
            return CLIInstallStatus(tool: tool.rawValue, state: "installed", message: "已就绪", command: Self.installCommand(for: tool))
        }
        if let saved = states[tool], saved.state == "failed" {
            return saved
        }
        return CLIInstallStatus(tool: tool.rawValue, state: "missing", message: "未安装，可后台自动安装", command: Self.installCommand(for: tool))
    }

    public func allStatuses() -> [CLIInstallStatus] {
        Self.managedTools.map { status(for: $0) }
    }

    /// Starts a quiet, sequential background install for any missing CLIs without blocking UI.
    public func ensureAllMissingInBackground() {
        guard backgroundSweep == nil else { return }
        let missing = Self.managedTools.filter { !Self.isInstalled($0) && activeTasks[$0] == nil }
        guard !missing.isEmpty else { return }
        backgroundSweep = Task { [weak self] in
            defer { Task { await self?.clearSweep() } }
            for tool in missing {
                if Task.isCancelled { break }
                guard let self else { break }
                _ = await self.installAndWait(tool)
            }
        }
    }

    private func clearSweep() {
        backgroundSweep = nil
    }

    /// Trigger non-blocking installation for one tool (idempotent if already installing or installed).
    @discardableResult
    public func startInstall(_ tool: LocalCLITool) -> CLIInstallStatus {
        guard tool != .shell else {
            return CLIInstallStatus(tool: tool.rawValue, state: "installed", message: "系统内置", command: "")
        }
        if Self.isInstalled(tool) {
            let ready = CLIInstallStatus(tool: tool.rawValue, state: "installed", message: "已就绪", command: Self.installCommand(for: tool))
            states[tool] = ready
            return ready
        }
        if let current = states[tool], activeTasks[tool] != nil {
            return current
        }
        let cmd = Self.installCommand(for: tool)
        let running = CLIInstallStatus(tool: tool.rawValue, state: "installing", message: "正在后台安装 \(tool.title)…", command: cmd)
        states[tool] = running
        notify()
        let task = Task<CLIInstallStatus, Never> { [weak self] in
            let outcome = await Self.runOfficialInstaller(for: tool, command: cmd)
            await self?.finish(tool: tool, status: outcome)
            return outcome
        }
        activeTasks[tool] = task
        return running
    }

    public func installAndWait(_ tool: LocalCLITool) async -> CLIInstallStatus {
        _ = startInstall(tool)
        if let task = activeTasks[tool] {
            return await task.value
        }
        return status(for: tool)
    }

    private func finish(tool: LocalCLITool, status: CLIInstallStatus) {
        activeTasks.removeValue(forKey: tool)
        states[tool] = status
        notify()
    }

    private func notify() {
        let cb = onChanged
        Task { @MainActor in cb?() }
    }

    private static func runOfficialInstaller(for tool: LocalCLITool, command: String) async -> CLIInstallStatus {
        guard !command.isEmpty else {
            return CLIInstallStatus(tool: tool.rawValue, state: "failed", message: "无可用安装命令", command: command)
        }
        // Verify npm exists before running npm-based installers so we give an actionable message.
        let env = LocalCLIOptions.launchEnvironment()
        if command.hasPrefix("npm ") {
            let hasNpm = LocalCLIOptions.searchDirectories.contains {
                FileManager.default.isExecutableFile(atPath: URL(fileURLWithPath: $0).appendingPathComponent("npm").path)
            }
            if !hasNpm {
                return CLIInstallStatus(tool: tool.rawValue, state: "failed", message: "安装 \(tool.title) 需要 Node.js / npm，请先安装 Node.js 后重试。", command: command)
            }
        }
        return await Task.detached(priority: .utility) { () async -> CLIInstallStatus in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-lc", command]
            process.environment = env
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            do {
                try process.run()
            } catch {
                return CLIInstallStatus(tool: tool.rawValue, state: "failed", message: "启动安装进程失败：\(error.localizedDescription)", command: command)
            }
            let deadline = Date().addingTimeInterval(240)
            while process.isRunning && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(300))
            }
            if process.isRunning {
                process.terminate()
                return CLIInstallStatus(tool: tool.rawValue, state: "failed", message: "后台安装超时（已超过 4 分钟），请检查网络后重试。", command: command)
            }
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            if process.terminationStatus == 0 && Self.isInstalled(tool) {
                return CLIInstallStatus(tool: tool.rawValue, state: "installed", message: "\(tool.title) 已安装就绪", command: command)
            }
            let combined = (String(data: errData, encoding: .utf8) ?? "") + "\n" + (String(data: outData, encoding: .utf8) ?? "")
            let tail = combined.split(whereSeparator: \.isNewline).suffix(3).joined(separator: " | ").prefix(220)
            let reason = tail.isEmpty ? "安装退出码 \(process.terminationStatus)" : String(tail)
            return CLIInstallStatus(tool: tool.rawValue, state: "failed", message: reason, command: command)
        }.value
    }
}
