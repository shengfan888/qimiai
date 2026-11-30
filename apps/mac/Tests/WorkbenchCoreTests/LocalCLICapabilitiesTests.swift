import Foundation
import Testing
@testable import WorkbenchCore

@Suite struct LocalCLICapabilitiesTests {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test func claudeConfigurationUsesWorkspacePrecedenceAndAllowlistedEnvironment() throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let custom = root.appendingPathComponent("custom")
        let workspace = root.appendingPathComponent("workspace")
        try write(#"{"model":"ignored-home"}"#, to: root.appendingPathComponent(".claude/settings.json"))
        try write(#"{"model":"sonnet","effortLevel":"low","env":{"ANTHROPIC_DEFAULT_OPUS_MODEL":"gateway-opus","ANTHROPIC_AUTH_TOKEN":"secret-never-project"},"modelPicker":{"options":[{"model":"custom-model","label":"Custom"}]}}"#, to: custom.appendingPathComponent("settings.json"))
        try write(#"{"model":"opus","effortLevel":"high","modelPicker":{"options":[{"model":"untrusted-picker"}]}}"#, to: workspace.appendingPathComponent(".claude/settings.json"))
        try write(#"{"modelSettings":{"gateway-opus":{"effortLevel":"xhigh"}},"env":{"ANTHROPIC_MODEL":"opus"}}"#, to: workspace.appendingPathComponent(".claude/settings.local.json"))
        let result = LocalCLIConfiguration.claude(directory: workspace, home: root, environment: ["CLAUDE_CONFIG_DIR": custom.path, "ANTHROPIC_MODEL": "shell-model"])
        #expect(result.model.value == "opus" && result.model.source == "claude-local-settings")
        #expect(result.effort.value == "xhigh" && result.effort.source == "claude-local-settings")
        #expect(result.aliases == ["opus": "gateway-opus"])
        #expect(result.extraModels.map(\.id) == ["custom-model"])
        #expect(!String(describing: result).contains("secret-never-project"))
        #expect(!result.incomplete)
    }

    @Test func malformedAndOversizedClaudeLayersDegradeWithoutLosingReadableSettings() throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("workspace")
        try write(#"{"model":"opus","effortLevel":"medium"}"#, to: root.appendingPathComponent(".claude/settings.json"))
        let linked = root.appendingPathComponent("linked-claude")
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("settings.json"), withDestinationURL: root.appendingPathComponent(".claude/settings.json"))
        try write("{not JSON", to: workspace.appendingPathComponent(".claude/settings.json"))
        try write(String(repeating: " ", count: LocalCLIConfiguration.fileLimit + 1), to: workspace.appendingPathComponent(".claude/settings.local.json"))
        let result = LocalCLIConfiguration.claude(directory: workspace, home: root, environment: [:])
        #expect(result.incomplete && result.model.value == "opus" && result.effort.value == "medium")
        #expect(LocalCLIConfiguration.claude(directory: nil, home: root, environment: ["CLAUDE_CONFIG_DIR": linked.path]).model.value == "opus")
        let noWorkspace = LocalCLIConfiguration.claude(directory: nil, home: root, environment: ["ANTHROPIC_MODEL": "env-model", "CLAUDE_CODE_EFFORT_LEVEL": "max"])
        #expect(noWorkspace.model.value == "env-model" && noWorkspace.model.source == "claude-environment")
        #expect(noWorkspace.effort.value == "max")
    }

    @Test func codexFallbackHonorsHomeProfileAndRejectsAmbiguousTOML() throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let custom = root.appendingPathComponent("codex")
        try write("""
        model = "base-model" # comment
        model_reasoning_effort = 'medium'
        profile = "work"
        [profiles."work"]
        model = "profile-model"
        model_reasoning_effort = "xhigh"
        [model_providers.gateway]
        model = "not-a-root-model"
        api_key = "never-project"
        """, to: custom.appendingPathComponent("config.toml"))
        let result = LocalCLIConfiguration.codex(home: root, environment: ["CODEX_HOME": custom.path])
        #expect(result.model.value == "profile-model" && result.model.source == "codex-profile-config")
        #expect(result.effort.value == "xhigh" && !result.incomplete)
        for contents in ["model = unquoted", "note = '''\nmodel = \"fake\"\n'''", "values = [\nmodel = \"fake\"\n]", "model = \"one\"\nmodel = \"two\""] {
            try write(contents, to: custom.appendingPathComponent("config.toml"))
            let invalid = LocalCLIConfiguration.codex(home: root, environment: ["CODEX_HOME": custom.path])
            #expect(invalid.incomplete && invalid.model.value == nil)
        }
    }

    @Test func codexCatalogKeepsModelSpecificEffortsAndDropsUnsafeMetadata() throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"data":[{"id":"id","model":"actual","displayName":"Actual","supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"future-level"},{"reasoningEffort":"bad\nvalue"}],"defaultReasoningEffort":"low","api_key":"must-not-cross"},{"id":"duplicate","model":"actual"},{"id":"bad\nmodel"}]}"#.utf8))
        let result = LocalCLICapabilities.parseCodex(config: .object([:]), catalog: value, installed: true)
        #expect(result.models.count == 1 && result.models[0].defaultEffort == "low")
        #expect(result.efforts == ["low", "future-level"])
        #expect(result.model.value == nil && result.effort.value == nil)
        #expect(!String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains("must-not-cross"))
    }

    @Test func claudeAliasesUseToolEffortsWithoutClaimingModelCapabilities() async throws {
        let result = await LocalCLICapabilities.inspect(tool: .claude, directory: nil)
        let alias = try #require(result.models.first { $0.id == "opus" })
        #expect(alias.efforts == nil)
        let choices = alias.efforts ?? result.efforts
        #expect(choices.contains("high"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FDE_TEST_INSTALLED_CLI"] == "1"))
    func installedCodexReturnsReadOnlyMetadata() async throws {
        let start = Date()
        let executable = try LocalCLIOptions(tool: .codex).executable()
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let metadata = try await CodexMetadataReader.read(executable: executable, directory: directory)
        let result = LocalCLICapabilities.parseCodex(config: metadata.config, catalog: metadata.catalog, installed: true)
        #expect(!metadata.catalogUnavailable && !result.models.isEmpty)
        #expect(Date().timeIntervalSince(start) < 8)
        print("Read-only Codex metadata: model=\(result.model.value ?? "CLI default"), effort=\(result.effort.value ?? "CLI default"), models=\(result.models.count), elapsed=\(Date().timeIntervalSince(start))s")
    }

    @Test func codexMetadataReadsShortPipeResponsesWhileServerWaitsForNextRequest() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("fake-codex")
        try write("""
        #!/bin/sh
        IFS= read -r request
        case "$request" in *'"method":"initialize"'*) ;; *) exit 10;; esac
        printf '%s\\n' '{"id":1,"result":{}}'
        IFS= read -r notification
        case "$notification" in *'"method":"initialized"'*) ;; *) exit 11;; esac
        IFS= read -r request
        case "$request" in *'config'*'read'*) ;; *) exit 12;; esac
        printf '%s\\n' '{"id":2,"result":{"config":{"model":"fixture-model"}}}'
        IFS= read -r request
        case "$request" in *'model'*'list'*) ;; *) exit 13;; esac
        printf '%s\\n' '{"id":3,"result":{"data":[]}}'
        while IFS= read -r request; do :; done
        """, to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let start = Date()
        let metadata = try await CodexMetadataReader.read(executable: executable, directory: root)
        #expect(Date().timeIntervalSince(start) < 3)
        #expect(metadata.config.object?["config"]?.object?["model"]?.string == "fixture-model")
        #expect(!metadata.catalogUnavailable)
    }

    @Test func configurationEnvironmentAndExplicitOptionsReachBothLaunchPaths() throws {
        let environment = LocalCLIOptions.launchEnvironment(inherited: ["CODEX_HOME": "/custom/codex", "CLAUDE_CONFIG_DIR": "/custom/claude", "ANTHROPIC_MODEL": "gateway", "ANTHROPIC_AUTH_TOKEN": "not-inherited", "UNRELATED_SECRET": "not-inherited"])
        #expect(environment["CODEX_HOME"] == "/custom/codex" && environment["CLAUDE_CONFIG_DIR"] == "/custom/claude")
        #expect(environment["ANTHROPIC_MODEL"] == "gateway" && environment["ANTHROPIC_AUTH_TOKEN"] == nil && environment["UNRELATED_SECRET"] == nil)
        let options = LocalCLIOptions(tool: .claude, model: "opus", effort: "max")
        for args in [try options.arguments(conversationID: Identifiers.uuid7()), try StructuredCLI.arguments(options: options, conversationID: Identifiers.uuid7(), resumeID: nil)] {
            #expect(args.contains("--model") && args.contains("opus") && args.contains("--effort"))
            let index = try #require(args.firstIndex(of: "--settings"))
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(args[index + 1].utf8))
            #expect(value.object?["env"]?.object?["CLAUDE_CODE_EFFORT_LEVEL"]?.string == "max")
        }
        #expect(throws: (any Error).self) { try StructuredCLI.arguments(options: LocalCLIOptions(tool: .dsh), conversationID: Identifiers.uuid7(), resumeID: nil) }
        #expect(try LocalCLIOptions(tool: .dsh).arguments(conversationID: Identifiers.uuid7()) == ["--profile", "tui"])
    }

    @Test func piAndAntigravityExposeOnlyKnownConfigurationFields() throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try write(#"{"defaultProvider":"provider","defaultModel":"model","defaultThinkingLevel":"high","apiKey":"hidden"}"#, to: root.appendingPathComponent(".pi/agent/settings.json"))
        let pi = LocalCLIConfiguration.pi(directory: nil, home: root, environment: [:])
        #expect(pi.model.value == "provider/model" && pi.effort.value == "high")
        try write(#"{"model":"My model","token":"hidden"}"#, to: root.appendingPathComponent(".gemini/antigravity-cli/settings.json"))
        let agy = LocalCLIConfiguration.antigravity(home: root)
        #expect(agy.model.value == "My model" && agy.effort.value == nil)
        #expect(!String(describing: pi).contains("hidden") && !String(describing: agy).contains("hidden"))
    }
}
