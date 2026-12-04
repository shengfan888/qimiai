import Foundation
import CryptoKit
import Darwin

/// A revision snapshot chosen by the user. Long methodology stays in local files;
/// credentials, provider configuration and automatic conclusions never enter it.
public struct SessionRoleContext: Codable, Equatable, Sendable {
    public var personaID: String?
    public var personaRevision: Int?
    public var coreCharter: String
    public var workflowRules: [String]
    public var playbookMarkdown: String
    public var projectBrief: String?
    public init(personaID: String? = nil, personaRevision: Int? = nil, coreCharter: String = "",
                workflowRules: [String] = [], playbookMarkdown: String = "", projectBrief: String? = nil) {
        self.personaID = personaID; self.personaRevision = personaRevision
        self.coreCharter = coreCharter; self.workflowRules = workflowRules
        self.playbookMarkdown = playbookMarkdown; self.projectBrief = projectBrief
    }
    public func validate() throws {
        guard coreCharter.count <= 2400, workflowRules.count <= 20,
              workflowRules.allSatisfy({ $0.count <= 500 }), playbookMarkdown.count <= 30_000,
              (projectBrief?.count ?? 0) <= 3600 else { throw WorkbenchError.invalid("角色或项目摘要超过本地上下文上限") }
    }
    public static func persona(_ value: JSONValue) throws -> Self {
        guard let row = value.object, let id = row["id"]?.string,
              let revision = row["revision"]?.integer, let charter = row["core_charter"]?.string,
              let playbook = row["playbook_markdown"]?.string, row["archived"] != .bool(true) else {
            throw WorkbenchError.invalid("角色详情无效或已归档")
        }
        let context = Self(personaID: id, personaRevision: Int(revision), coreCharter: charter,
            workflowRules: row["workflow_rules"]?.array?.compactMap(\.string) ?? [], playbookMarkdown: playbook)
        try context.validate(); return context
    }
    public static func brief(_ value: JSONValue) throws -> String {
        guard let row = value.object, let revision = row["revision"]?.integer else { throw WorkbenchError.invalid("项目摘要无效") }
        var lines = ["# 已确认的项目摘要 · 版本 \(revision)", row["goal"]?.string ?? ""]
        for (key, title) in [("constraints", "约束"), ("decisions", "决策"), ("blockers", "阻碍"), ("next_actions", "下一步")] {
            let items = row[key]?.array?.compactMap(\.string) ?? []
            if !items.isEmpty { lines += ["## \(title)"] + items.map { "- " + $0 } }
        }
        let glossary = row["glossary"]?.array?.compactMap { entry -> String? in
            guard let term = entry.object?["term"]?.string, let meaning = entry.object?["meaning"]?.string else { return nil }
            return "- \(term)：\(meaning)"
        } ?? []
        if !glossary.isEmpty { lines += ["## 术语"] + glossary }
        return lines.joined(separator: "\n")
    }
}

public struct SessionContextLaunch: Sendable {
    public let instructions: String
    public let directory: URL
    public let digest: String
}

public enum SessionContextFiles {
    public static func prepare(record: LocalConversation, scope: String) throws -> SessionContextLaunch? {
        let legacy = record.instructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard record.context != nil || !legacy.isEmpty else { return nil }
        var context = record.context ?? SessionRoleContext()
        if record.context == nil {
            // Existing long role prompts remain intact without being repeated in each user message.
            if legacy.count <= 2400 { context.coreCharter = legacy }
            else { context.playbookMarkdown = legacy }
        }
        try context.validate(); try Identifiers.requireUUID7(record.id)
        let owner = String(SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16))
        let relative = ".fde/sessions/\(owner)/\(record.id)"
        let workspace = URL(fileURLWithPath: record.workspace).standardizedFileURL.resolvingSymlinksInPath()
        let directory = try safeURL(workspace, relative)
        // Exclusion must succeed before any private context is created. Git's
        // common info/exclude also covers linked worktrees without editing a
        // user's tracked .gitignore or changing existing directory permissions.
        try protectGitContext(workspace: workspace, relative: relative)
        let descriptor = try openDirectory(directory, create: true)
        defer { Darwin.close(descriptor) }
        let rules = context.workflowRules.map { "- " + $0 }.joined(separator: "\n")
        let compactRules = rules.count <= 1600 ? rules : "完整工作方法见 PLAYBOOK.md，按任务需要读取。"
        let playbook = "# \(record.roleName ?? "当前角色")\n\n" + context.playbookMarkdown + (rules.isEmpty ? "" : "\n\n## 工作方法\n" + rules)
        let brief = context.projectBrief ?? "# 项目摘要\n尚未载入已确认摘要。"
        let snapshot = try JSONEncoder().encode(["session-context-v1", relative, record.roleName ?? "通用助手", context.coreCharter, rules, playbook, brief])
        let digest = SHA256.hash(data: snapshot).map { String(format: "%02x", $0) }.joined()
        let instructions = """
        用户为本会话选择的职能：\(record.roleName ?? "通用助手")。它不扩大访问权限。
        会话上下文版本：\(digest.prefix(12))。
        \(context.coreCharter)
        \(compactRules)
        本会话参考目录：\(relative)/
        复杂任务按需读取 PLAYBOOK.md；项目共识见 PROJECT_CONTEXT.md，已确认的会话记忆见 MEMORY.md。
        压缩或恢复后需要时重新读取这些文件。只把用户确认的结论写入 MEMORY.md，不把建议当事实。
        """
        for (name, content) in [("PLAYBOOK.md", playbook), ("PROJECT_CONTEXT.md", brief), ("ROLE.md", instructions)] {
            try writeContext(Data(content.utf8), name: name, directory: descriptor)
        }
        try writeContext(Data("# 已确认的会话记忆\n\n尚无已确认条目。仅在用户确认后记录约束、决策和下一步，保持简短。\n".utf8),
                         name: "MEMORY.md", directory: descriptor, preserveExisting: true)
        return SessionContextLaunch(instructions: instructions, directory: directory, digest: digest)
    }
    private static func safeURL(_ root: URL, _ relative: String) throws -> URL {
        let target = root.appendingPathComponent(relative).standardizedFileURL
        guard target.resolvingSymlinksInPath().path == target.path else { throw WorkbenchError.permission("会话参考目录包含符号链接，请改用普通工作区目录") }
        return target
    }
    /// Opens every component without following symlinks. Only newly created
    /// directories receive mode 0700; existing repository permissions stay intact.
    private static func openDirectory(_ url: URL, create: Bool) throws -> Int32 {
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw WorkbenchError.io("open directory root", errno) }
        do {
            // Foundation deliberately retains macOS aliases such as /var even
            // after resolvingSymlinksInPath(). Resolve only the OS-owned first
            // component; every component below it still uses O_NOFOLLOW.
            let components = url.path.split(separator: "/").map(String.init)
            guard let first = components.first, let physical = realpath("/" + first, nil) else {
                throw WorkbenchError.io("resolve filesystem root", errno)
            }
            let physicalRoot = String(cString: physical); free(physical)
            let path = physicalRoot.split(separator: "/").map(String.init) + components.dropFirst()
            for component in path {
                var next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                if next < 0, errno == ENOENT, create {
                    guard mkdirat(descriptor, component, 0o700) == 0 || errno == EEXIST else { throw WorkbenchError.io("create context directory", errno) }
                    next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                }
                guard next >= 0 else { throw WorkbenchError.permission("会话或 Git 元数据目录不可安全访问，未生成上下文") }
                Darwin.close(descriptor); descriptor = next
            }
            return descriptor
        } catch { Darwin.close(descriptor); throw error }
    }
    private static func append(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw WorkbenchError.io("write local context", errno) }
                offset += count
            }
        }
        guard fsync(descriptor) == 0 else { throw WorkbenchError.io("sync local context", errno) }
    }
    private static func writeContext(_ data: Data, name: String, directory: Int32, preserveExisting: Bool = false) throws {
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { throw WorkbenchError.permission("会话参考文件不是普通文件") }
            if preserveExisting { return }
        } else if errno != ENOENT { throw WorkbenchError.io("inspect context file", errno) }
        let temporary = "." + UUID().uuidString + ".part"
        let descriptor = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw WorkbenchError.io("create context file", errno) }
        defer { Darwin.close(descriptor); unlinkat(directory, temporary, 0) }
        try append(data, to: descriptor)
        if preserveExisting {
            // Do not overwrite a MEMORY.md created concurrently by the CLI.
            if linkat(directory, temporary, directory, name, 0) != 0 {
                guard errno == EEXIST, fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_mode & S_IFMT == S_IFREG else { throw WorkbenchError.permission("会话记忆文件已被替换，未覆盖") }
            }
        } else {
            guard renameat(directory, temporary, directory, name) == 0 else { throw WorkbenchError.io("replace context file", errno) }
        }
        guard fsync(directory) == 0 else { throw WorkbenchError.io("sync context directory", errno) }
    }
    private static func git(_ arguments: [String], workspace: URL) throws -> (Int32, String) {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-C", workspace.path] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "LC_ALL": "C",
                               "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        process.standardOutput = output; process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw WorkbenchError.unavailable("无法核验 Git 本地排除规则，未生成会话上下文") }
        let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard data.count <= 64 * 1024, let text = String(data: data, encoding: .utf8) else { throw WorkbenchError.invalid("Git 路径响应无效") }
        return (process.terminationStatus, text)
    }
    private static func protectGitContext(workspace: URL, relative: String) throws {
        var ancestor = workspace.standardizedFileURL, repository: URL?
        while true {
            var info = stat()
            if lstat(ancestor.appendingPathComponent(".git").path, &info) == 0 {
                guard [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT) else { throw WorkbenchError.permission("Git 元数据入口不是普通目录或文件") }
                repository = ancestor; break
            }
            guard errno == ENOENT else { throw WorkbenchError.io("inspect Git directory", errno) }
            if ancestor.path == "/" { break }
            let parent = ancestor.deletingLastPathComponent().standardizedFileURL
            if parent.path == ancestor.path { break }; ancestor = parent
        }
        guard let repository else { return }
        let (status, output) = try git(["rev-parse", "--path-format=absolute", "--git-path", "info/exclude"], workspace: workspace)
        let path = output.trimmingCharacters(in: .newlines)
        guard status == 0, path.hasPrefix("/"), !path.contains("\n"), !path.contains("\0") else { throw WorkbenchError.permission("无法确定 Git 本地排除文件，未生成会话上下文") }
        let exclude = URL(fileURLWithPath: path).standardizedFileURL
        guard exclude.lastPathComponent == "exclude", exclude.deletingLastPathComponent().lastPathComponent == "info" else { throw WorkbenchError.invalid("Git 排除文件位置无效") }
        // rev-parse resolves linked worktrees to their common Git directory.
        let gitDirectory = try openDirectory(exclude.deletingLastPathComponent().deletingLastPathComponent(), create: false)
        defer { Darwin.close(gitDirectory) }
        if mkdirat(gitDirectory, "info", 0o700) != 0, errno != EEXIST { throw WorkbenchError.io("create Git info directory", errno) }
        let infoDirectory = openat(gitDirectory, "info", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard infoDirectory >= 0 else { throw WorkbenchError.permission("Git info 目录不可安全访问") }
        defer { Darwin.close(infoDirectory) }
        let descriptor = openat(infoDirectory, "exclude", O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw WorkbenchError.permission("Git 本地排除文件不可安全访问") }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size <= 1_048_576, flock(descriptor, LOCK_EX) == 0 else { throw WorkbenchError.permission("Git 本地排除规则必须是普通文件") }
        defer { flock(descriptor, LOCK_UN) }
        let existing = try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).readToEnd() ?? Data()
        guard let text = String(data: existing, encoding: .utf8) else { throw WorkbenchError.invalid("Git 本地排除文件不是 UTF-8 文本") }
        let subpath = workspace.pathComponents.dropFirst(repository.pathComponents.count).joined(separator: "/")
        let pattern = (subpath.isEmpty ? "" : subpath + "/") + ".fde/sessions/"
        guard !pattern.contains("\n"), !pattern.contains("\r") else { throw WorkbenchError.invalid("工作区路径无法安全写入 Git 排除规则") }
        let escaped = pattern.reduce(into: "") { value, character in
            if "\\ *?[]#!".contains(character) { value.append("\\") }; value.append(character)
        }
        let block = "# FDE Workbench local session context\n/" + escaped + "\n"
        if !text.hasSuffix(block) {
            try append(Data(((text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + block).utf8), to: descriptor)
            guard fsync(infoDirectory) == 0 else { throw WorkbenchError.io("sync Git exclusion", errno) }
        }
        let targets = ["PLAYBOOK.md", "PROJECT_CONTEXT.md", "ROLE.md", "MEMORY.md"].map { relative + "/" + $0 }
        let (checked, ignored) = try git(["-c", "core.quotePath=false", "check-ignore", "--"] + targets, workspace: workspace)
        guard checked == 0, Set(ignored.split(separator: "\n").map(String.init)) == Set(targets) else {
            throw WorkbenchError.permission("Git 仍可能跟踪会话上下文，请检查现有跟踪或忽略规则；本次未生成上下文")
        }
    }
    /// JSON quoted strings are also valid TOML basic strings for these bounded values.
    public static func codexOverride(_ instructions: String) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.withoutEscapingSlashes]
        let encoded = try encoder.encode(instructions)
        return "developer_instructions=" + String(decoding: encoded, as: UTF8.self)
    }
}
