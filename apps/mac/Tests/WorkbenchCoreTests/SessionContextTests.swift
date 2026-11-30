import Foundation
import Testing
@testable import WorkbenchCore

@Suite struct SessionContextTests {
    @Test func methodologyStaysOnDiskAndConfirmedMemorySurvivesRoleChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var record = LocalConversation(title: "方案", tool: "claude", workspace: root.path)
        record.roleName = "架构师"
        record.context = SessionRoleContext(coreCharter: "先理解约束", workflowRules: ["只做必要检查"], playbookMarkdown: "不应重复注入的长方法论", projectBrief: "已确认：本机采集")
        let first = try #require(try SessionContextFiles.prepare(record: record, scope: "account-a"))
        #expect(first.instructions.contains("先理解约束"))
        #expect(!first.instructions.contains("不应重复注入的长方法论"))
        #expect(try String(contentsOf: first.directory.appendingPathComponent("PLAYBOOK.md"), encoding: .utf8).contains("不应重复注入的长方法论"))
        let memory = first.directory.appendingPathComponent("MEMORY.md")
        try Data("用户确认的约束".utf8).write(to: memory)
        record.context?.coreCharter = "先明确客户目标"
        let changed = try #require(try SessionContextFiles.prepare(record: record, scope: "account-a"))
        #expect(changed.digest != first.digest)
        var previous = changed
        for revision in 1...3 {
            if revision == 1 { record.context?.playbookMarkdown += "\n新增长方法论" }
            if revision == 2 { record.context?.projectBrief = "新的已确认项目摘要" }
            if revision == 3 { record.context?.workflowRules = Array(repeating: String(repeating: "长工作方法", count: 50), count: 10) }
            let next = try #require(try SessionContextFiles.prepare(record: record, scope: "account-a"))
            #expect(next.digest != previous.digest && next.instructions != previous.instructions)
            #expect(next.instructions.contains(String(next.digest.prefix(12))))
            previous = next
        }
        record.context?.workflowRules[0] += "新修订"
        let longRules = try #require(try SessionContextFiles.prepare(record: record, scope: "account-a"))
        #expect(longRules.digest != previous.digest && longRules.instructions != previous.instructions)
        #expect(try String(contentsOf: memory, encoding: .utf8) == "用户确认的约束")
        let other = try #require(try SessionContextFiles.prepare(record: record, scope: "account-b"))
        #expect(other.directory != first.directory)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("AGENTS.md").path))
    }
    @Test func contextsRejectEscapingSymlinksAndPreserveLegacyRoles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        var record = LocalConversation(title: "旧角色", tool: "codex", workspace: root.path)
        record.instructions = String(repeating: "完整的旧职能要求。", count: 500)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(".fde"), withDestinationURL: outside)
        #expect(throws: (any Error).self) { try SessionContextFiles.prepare(record: record, scope: "a") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        try FileManager.default.removeItem(at: root.appendingPathComponent(".fde"))
        let context = try #require(try SessionContextFiles.prepare(record: record, scope: "a"))
        #expect(context.instructions.count < 1000)
        #expect(try String(contentsOf: context.directory.appendingPathComponent("PLAYBOOK.md"), encoding: .utf8).contains(record.instructions!))
    }
    @Test func nativeSystemChannelsKeepUserInputAndConfigurationSeparate() throws {
        let id = Identifiers.uuid7(), instructions = "角色：架构师\n引用：\"文件\"，路径 a/b"
        let claude = try StructuredCLI.arguments(options: LocalCLIOptions(tool: .claude), conversationID: id, resumeID: id, systemInstructions: instructions)
        #expect(claude.contains("--append-system-prompt"))
        #expect(claude.contains("--system-prompt-snapshot"))
        #expect(claude.contains(instructions))
        let codex = try StructuredCLI.arguments(options: LocalCLIOptions(tool: .codex), conversationID: id, resumeID: id, systemInstructions: instructions)
        let override = try #require(codex.first { $0.hasPrefix("developer_instructions=") })
        #expect(!override.contains(#"\/"#))
        #expect(try JSONDecoder().decode(String.self, from: Data(override.dropFirst("developer_instructions=".count).utf8)) == instructions)
        #expect(try StructuredCLI.input("用户本轮任务", tool: .codex) == Data("用户本轮任务".utf8))
    }

    private func git(_ arguments: [String], at directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-optional-locks", "-C", directory.path, "-c", "user.name=Local Fixture", "-c", "user.email=fixture@example.invalid", "-c", "core.hooksPath=/dev/null"] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": directory.path, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw WorkbenchError.invalid("Synthetic Git fixture failed") }
    }
    @Test func gitWorktreesUseCommonLocalExclusionWithoutChangingUserRulesOrPermissions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appendingPathComponent("repository"), worktree = root.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try git(["init", "--quiet"], at: repository)
        try git(["commit", "--allow-empty", "--quiet", "-m", "Synthetic session fixture"], at: repository)
        try git(["worktree", "add", "--quiet", "-b", "fixture", worktree.path], at: repository)
        let userRules = Data("# User exclusions\n*.cache\n".utf8)
        let ignore = worktree.appendingPathComponent(".gitignore")
        try userRules.write(to: ignore)
        let info = repository.appendingPathComponent(".git/info"), exclude = info.appendingPathComponent("exclude")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: info.path)
        let workspace = worktree.appendingPathComponent("project [one]")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        var record = LocalConversation(title: "角色", tool: "claude", workspace: workspace.path)
        record.context = SessionRoleContext(coreCharter: "只用确认内容")
        _ = try SessionContextFiles.prepare(record: record, scope: "a")
        let once = try Data(contentsOf: exclude)
        _ = try SessionContextFiles.prepare(record: record, scope: "a")
        #expect(try Data(contentsOf: exclude) == once)
        #expect(String(decoding: once, as: UTF8.self).contains("/project\\ \\[one\\]/.fde/sessions/"))
        #expect(try Data(contentsOf: ignore) == userRules)
        #expect((try FileManager.default.attributesOfItem(atPath: info.path)[.posixPermissions] as? NSNumber)?.intValue == 0o755)
        #expect(ScanPolicy().exclusion(relativePath: "a/.fde/sessions/private/ROLE.md") == .scope)
        #expect(ScanPolicy().exclusion(relativePath: ".fde-other/file.md") == .scope)
        #expect(ScanPolicy().exclusion(relativePath: "ordinary.fde/file.md") == nil)
    }
    @Test func unsafeOrOverriddenGitExclusionRefusesContextBeforeWritingPrivateFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git(["init", "--quiet"], at: root)
        let outside = root.appendingPathComponent("outside.txt"), exclude = root.appendingPathComponent(".git/info/exclude")
        try Data("untouched".utf8).write(to: outside)
        try FileManager.default.removeItem(at: exclude)
        try FileManager.default.createSymbolicLink(at: exclude, withDestinationURL: outside)
        var record = LocalConversation(title: "角色", tool: "claude", workspace: root.path)
        record.context = SessionRoleContext(coreCharter: "私有上下文")
        #expect(throws: (any Error).self) { try SessionContextFiles.prepare(record: record, scope: "a") }
        #expect(try String(contentsOf: outside, encoding: .utf8) == "untouched")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".fde").path))
        try FileManager.default.removeItem(at: exclude)
        try FileManager.default.createDirectory(at: exclude, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try SessionContextFiles.prepare(record: record, scope: "a") }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".fde").path))
        try FileManager.default.removeItem(at: exclude)
        try Data("!/.fde/sessions/\n!/.fde/sessions/**\n".utf8).write(to: root.appendingPathComponent(".gitignore"))
        #expect(throws: (any Error).self) { try SessionContextFiles.prepare(record: record, scope: "a") }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".fde").path))
    }
}
