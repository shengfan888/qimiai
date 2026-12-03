import Foundation
import Testing
@testable import WorkbenchCore

@Suite struct LocalWorkbenchTests {
    @Test func cliInheritanceOmitsOverridesAndExplicitChoicesRemain() throws {
        for tool in [LocalCLITool.claude, .codex, .antigravity, .dsh, .piagent] {
            let options = LocalCLIOptions(tool: tool)
            #expect(options.model.isEmpty && options.effort.isEmpty)
            let terminal = try options.arguments(conversationID: Identifiers.uuid7())
            var variants = [terminal]
            if tool == .dsh {
                #expect(throws: (any Error).self) { try StructuredCLI.arguments(options: options, conversationID: Identifiers.uuid7(), resumeID: nil) }
            } else {
                variants.append(try StructuredCLI.arguments(options: options, conversationID: Identifiers.uuid7(), resumeID: nil))
            }
            for args in variants {
                #expect(!args.contains("--model")); #expect(!args.contains("--effort")); #expect(!args.contains("--thinking"))
                #expect(!args.contains(where: { $0.hasPrefix("model_reasoning_effort=") }))
            }
            if tool != .dsh {
                let explicit = LocalCLIOptions(tool: tool, model: "existing-choice", effort: "high")
                let preserved = try JSONDecoder().decode(LocalCLIOptions.self, from: JSONEncoder().encode(explicit))
                #expect(preserved == explicit)
                let args = try StructuredCLI.arguments(options: preserved, conversationID: Identifiers.uuid7(), resumeID: nil)
                #expect(args.contains("existing-choice")); #expect(args.contains("high") || args.contains("model_reasoning_effort=\"high\""))
            }
        }
    }
    @Test func dynamicCodexEffortTokensRemainBounded() throws {
        let options = LocalCLIOptions(tool: .codex, effort: "future-effort")
        #expect(try StructuredCLI.arguments(options: options, conversationID: Identifiers.uuid7(), resumeID: nil).contains("model_reasoning_effort=\"future-effort\""))
        for effort in ["xhigh\"", "high\nother", String(repeating: "a", count: 41)] {
            #expect(throws: (any Error).self) { try StructuredCLI.arguments(options: LocalCLIOptions(tool: .codex, effort: effort), conversationID: Identifiers.uuid7(), resumeID: nil) }
        }
    }
    @Test func capabilitiesExposeOnlyObservedMetadata() throws {
        let config = JSONValue.object(["config": .object(["model": .string("observed-model"), "model_reasoning_effort": .string("xhigh"), "api_key": .string("must-not-surface")])])
        let catalog = JSONValue.object([
            "data": .array([.object([
                "id": .string("actual-id"), "model": .string("actual-model"), "displayName": .string("Actual model"),
                "supportedReasoningEfforts": .array([.object(["reasoningEffort": .string("medium")])])
            ])])
        ])
        let result = LocalCLICapabilities.parseCodex(config: config, catalog: catalog, installed: true)
        #expect(result.model.value == "observed-model"); #expect(result.effort.value == "xhigh")
        #expect(result.models.count == 1 && result.models[0].id == "actual-model" && result.models[0].efforts == ["medium"])
        #expect(!String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains("must-not-surface"))
        let unknown = LocalCLICapabilities.parseCodex(config: .object([:]), catalog: .object([:]), installed: true)
        #expect(unknown.model.value == nil && unknown.effort.value == nil && unknown.models.isEmpty)
        #expect(unknown.effort.source == "cli-default-unresolved")
    }
    @Test func trustedLocalResourcesAndCloudProxyRejectAuthorityExpansion() throws {
        #expect(LocalWorkbenchOrigin.allows(URL(string: "fde-workbench://local/index.html#/agents")!))
        for raw in ["https://work.example/index.html", "fde-workbench://other/index.html", "fde-workbench://user@local/index.html", "fde-workbench://local:1/index.html", "fde-workbench://local/assets/evil.html"] {
            #expect(!LocalWorkbenchOrigin.allows(URL(string: raw)!))
        }
        for raw in ["fde-workbench://local/../secret", "fde-workbench://local/%2e%2e/secret", "fde-workbench://local/assets%2fsecret.js", "file:///etc/passwd"] {
            #expect(throws: (any Error).self) { try LocalWorkbenchOrigin.resourcePath(URL(string: raw)!) }
        }
        func request(_ path: String, method: String = "GET") throws -> WorkbenchBridgeRequest {
            try WorkbenchBridgeRequest.decode(["id": UUID().uuidString, "op": "request", "expectedActorID": "actor", "path": path, "method": method])
        }
        #expect(try WorkbenchCloudRequest(request("/v1/projects?limit=100")).path == ["projects"])
        #expect(try WorkbenchCloudRequest(request("/v1/agent-sessions")).method == "GET")
        for root in ["materials", "personas", "artifacts", "radar"] {
            #expect(try WorkbenchCloudRequest(request("/v1/" + root)).path == [root])
        }
        #expect(try WorkbenchCloudRequest(request("/v1/agent-sessions/" + Identifiers.uuid7() + "/assign", method: "POST")).method == "POST")
        for path in ["https://evil.test/v1/projects", "/v1/auth/me", "/v1/admin/users", "/v1/projects/../auth", "/v1/projects/%2e%2e/auth", "/v1/projects/id/members" , "/v1/projects//id"] {
            #expect(throws: (any Error).self) { try WorkbenchCloudRequest(request(path)) }
        }
        #expect(try WorkbenchCloudRequest(request("/v1/devices")).method == "GET")
        #expect(throws: (any Error).self) { try WorkbenchCloudRequest(request("/v1/devices", method: "POST")) }
        #expect(throws: (any Error).self) { try WorkbenchCloudRequest(request("/v1/agent-sessions/id/snapshot", method: "PUT")) }
        #expect(throws: (any Error).self) { try WorkbenchCloudRequest(request("/v1/agent-sessions/id/turns", method: "POST")) }
        #expect(try LocalWorkbenchOrigin.executionMessage(["run_id": Identifiers.uuid7(), "action": "open"], source: LocalWorkbenchOrigin.url, topFrame: true).action == .open)
        #expect(throws: (any Error).self) { try LocalWorkbenchOrigin.executionMessage(["run_id": Identifiers.uuid7(), "action": "open"], source: URL(string: "https://cloud.example")!, topFrame: true) }
        #expect(throws: (any Error).self) { try WorkbenchBridgeRequest.decode(["id": UUID().uuidString, "op": "request", "headers": ["Authorization": "forbidden"]]) }
    }
    @Test func localMaterialsAreDurableScopedAndRejectLostUpdates() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try DurableStore(url: root.appendingPathComponent("materials.sqlite"))
        let local = try LocalMaterialCatalog(store: store, directory: root, scope: "local", cloudScope: false)
        let cloud = try LocalMaterialCatalog(store: store, directory: root, scope: "account:one", cloudScope: true)
        let saved = try local.saveNote(id: nil, title: "本地草稿", text: "离线内容", revision: nil, projectID: nil, sourceURL: nil, sourceReference: nil)
        #expect(saved.syncState == "local" && saved.revision == 1)
        #expect(try cloud.all().isEmpty)
        #expect(throws: (any Error).self) { try cloud.record(saved.id) }
        let changed = try local.saveNote(id: saved.id, title: "已更新", text: "新内容", revision: 1, projectID: nil, sourceURL: nil, sourceReference: nil)
        #expect(changed.revision == 2)
        #expect(throws: (any Error).self) { try local.saveNote(id: saved.id, title: "过期窗口", text: "不能覆盖", revision: 1, projectID: nil, sourceURL: nil, sourceReference: nil) }
        let reopened = try LocalMaterialCatalog(store: store, directory: root, scope: "local", cloudScope: false)
        #expect(try reopened.preview(saved.id) == "新内容")
        try local.setPreference("draft:note", value: .string("草稿"))
        #expect(try cloud.preference("draft:note") == nil)
        #expect(try reopened.preference("draft:note") == .string("草稿"))
    }
}

private actor SnapshotTransportProbe {
    let blockedID: String
    let accountID: String
    let deviceID: String
    private(set) var count = 0
    init(blockedID: String, accountID: String, deviceID: String) {
        self.blockedID = blockedID; self.accountID = accountID; self.deviceID = deviceID
    }
    func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        count += 1
        let id = request.url!.pathComponents[3]
        let body = try JSONDecoder().decode(JSONValue.self, from: request.httpBody!)
        let sequence = body.object!["sync_sequence"]!.integer!
        #expect(request.httpMethod == "POST" && request.url?.lastPathComponent == "turns")
        let response = JSONValue.object(["accepted_sync_sequence": .integer(sequence), "session": .object([
            "id": .string(id), "sync_sequence": .integer(id == blockedID ? sequence + 1 : sequence),
            "owner_id": .string(accountID), "device_id": .string(deviceID)])])
        return (try JSONEncoder().encode(response), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite struct LocalCloudBoundaryTests {
    @Test func snapshotRequiresExactAcknowledgementAndOtherRecordsContinue() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try DurableStore(url: root.appendingPathComponent("history.sqlite"))
        let credential = try DeviceCredential(accountID: Identifiers.uuid7(), deviceID: Identifiers.uuid7(), token: "synthetic-only", expiresAt: Date().addingTimeInterval(3600))
        let catalog = try ConversationCatalog(store: store, accountID: credential.accountID, deviceID: credential.deviceID)
        let blocked = LocalConversation(title: "blocked", tool: "codex", workspace: root.path, options: LocalCLIOptions(tool: .codex))
        let accepted = LocalConversation(title: "accepted", tool: "codex", workspace: root.path, options: LocalCLIOptions(tool: .codex))
        for record in [blocked, accepted] {
            try catalog.save(record)
            try catalog.saveMessageData(Data(#"{"messages":[{"id":"one","role":"user","text":"fixture","createdAt":0}],"attachments":[]}"#.utf8), id: record.id)
        }
        let probe = SnapshotTransportProbe(blockedID: blocked.id, accountID: credential.accountID, deviceID: credential.deviceID)
        let client = try BackendClient(baseURL: URL(string: "https://fixture.invalid")!, transport: { try await probe.respond($0) }, credential: { credential })
        let sync = ConversationSnapshotSync(client: client, catalog: catalog, store: store)
        var failed = false
        do { try await sync.synchronize() } catch WorkbenchError.conflict { failed = true }
        #expect(failed)
        #expect(await probe.count == 2)
        let namespace = "agent-turn-outbox:" + credential.accountID + ":" + credential.deviceID
        #expect(try store.get(ConversationTurnCheckpoint.self, namespace: namespace, key: blocked.id)?.pending?.rejection != nil)
        #expect(try store.get(ConversationTurnCheckpoint.self, namespace: namespace, key: accepted.id)?.sequence == 1)
        do { try await sync.synchronize(); Issue.record("Unreconciled acknowledgement must remain a conflict") }
        catch WorkbenchError.conflict { }
        #expect(await probe.count == 2) // no unchanged permanent retry and no duplicate accepted upload
    }
    @Test func fixedAssetDownloadIsBoundedAndHeaderKeysMatchContract() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let version = Identifiers.uuid7()
        let credential = try DeviceCredential(accountID: Identifiers.uuid7(), deviceID: Identifiers.uuid7(), token: "synthetic-only", expiresAt: Date().addingTimeInterval(3600))
        let client = try BackendClient(baseURL: URL(string: "https://fixture.invalid")!, transport: { request in
            #expect(request.url?.path == "/v1/assets/versions/" + version + "/download")
            #expect(request.url?.query == "inline=true")
            let data = Data("<script>untrusted</script>".utf8)
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html", "Content-Length": String(data.count)])!)
        }, credential: { credential })
        let downloaded = try await client.downloadAsset(versionID: version, directory: root, maximumBytes: 1024)
        #expect(downloaded.mimeType == "application/octet-stream")
        #expect(try Data(contentsOf: downloaded.file) == Data("<script>untrusted</script>".utf8))
        var bounded = false
        do { _ = try await client.downloadAsset(versionID: version, directory: root, maximumBytes: 1) } catch WorkbenchError.unavailable { bounded = true }
        #expect(bounded)
        _ = try client.makeRequest(method: "POST", path: ["projects"], idempotencyKey: UUID().uuidString)
        #expect(throws: (any Error).self) { try client.makeRequest(method: "POST", path: ["projects"], idempotencyKey: "12345678\r\nInjected: no") }
        #expect(throws: (any Error).self) { try client.makeRequest(method: "PUT", path: ["projects", Identifiers.uuid7()], idempotencyKey: Identifiers.uuid7()) }
        _ = try client.makeRequest(method: "PUT", path: ["agent-sessions", Identifiers.uuid7(), "snapshot"], idempotencyKey: Identifiers.uuid7())
    }
    @Test func cliConfigurationSyncsClaudeModelSettingsCodexDesktopEffortsAndDSHSettings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".dsh"), withIntermediateDirectories: true)

        try Data(#"{"modelSettings":{"claude-opus-5-5":{"effortLevel":"xhigh"}}}"#.utf8)
            .write(to: root.appendingPathComponent(".claude/settings.json"))
        let claude = LocalCLIConfiguration.claude(directory: nil, home: root, environment: [:])
        #expect(claude.model.value == "claude-opus-5-5")
        #expect(claude.effort.value == "xhigh")
        #expect(claude.extraModels.contains(where: { $0.id == "claude-opus-5-5" && $0.defaultEffort == "xhigh" }))

        let codexToml = """
        model = "gpt-6-astra"
        model_reasoning_effort = "high"

        [desktop]
        enabled-reasoning-efforts = ["low", "medium", "high", "xhigh", "ultra", "max"]
        """
        try Data(codexToml.utf8).write(to: root.appendingPathComponent(".codex/config.toml"))
        let codex = LocalCLIConfiguration.codex(home: root, environment: [:])
        #expect(codex.model.value == "gpt-6-astra")
        #expect(codex.effort.value == "high")
        #expect(codex.efforts == ["low", "medium", "high", "xhigh", "ultra", "max"])

        let dshYaml = """
        llm-pi-ai:
          providers:
            deepseek-exec:
              reasoning: high
              models:
              - id: deepseek-flash
                name: DeepSeek V4.1 Flash (exec/high)
                reasoningEfforts:
                  false: null
                  low: low
                  high: high
                  max: max
        agent-default-model:
          provider: deepseek-official
          model: deepseek-flash
          reasoningEffort: max
        """
        try Data(dshYaml.utf8).write(to: root.appendingPathComponent(".dsh/settings.yaml"))
        let dsh = LocalCLIConfiguration.dsh(home: root, environment: [:])
        #expect(dsh.model.value == "deepseek-official/deepseek-flash")
        #expect(dsh.effort.value == "max")
        #expect(dsh.models.contains(where: { $0.id == "deepseek-official/deepseek-flash" }))
        #expect(dsh.models.contains(where: { $0.id == "deepseek-exec/deepseek-flash" }))
        #expect(dsh.efforts.contains("high") && dsh.efforts.contains("max"))

        let agyOutput = "\r⠋ Fetching available models...\rgemini-4-neon-high             Gemini 4 Neon (High)\nclaude-opus-5-5-high\tClaude Opus 5.5 (High)\n"
        let agyModels = LocalCLICapabilities.parseAntigravityModels(agyOutput)
        #expect(agyModels.count == 2)
        #expect(agyModels[0].id == "gemini-4-neon-high" && agyModels[0].name == "Gemini 4 Neon (High)")
        #expect(agyModels[1].id == "claude-opus-5-5-high" && agyModels[1].name == "Claude Opus 5.5 (High)")
        #expect(CLIInstaller.installCommand(for: .antigravity).contains("antigravity.google"))
        #expect(CLIInstaller.installCommand(for: .piagent).contains("@earendil-works/pi-coding-agent"))
    }
}
