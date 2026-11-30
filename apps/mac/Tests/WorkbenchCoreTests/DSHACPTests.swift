import Foundation
import Testing
@testable import WorkbenchCore

private actor DSHACPFixture {
    private var writes: [JSONValue] = []
    private var captured: [StructuredCLIEvent] = []
    func write(_ data: Data) throws { writes.append(try JSONDecoder().decode(JSONValue.self, from: data)) }
    func events(_ values: [StructuredCLIEvent]) { captured += values }
    func observed() -> [StructuredCLIEvent] { captured }
    func next() async throws -> JSONValue {
        for _ in 0..<200 {
            if !writes.isEmpty { return writes.removeFirst() }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw WorkbenchError.unavailable("Synthetic ACP request did not arrive")
    }
    func queued() -> Int { writes.count }
}

@Suite struct DSHACPTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FDE_TEST_DSH_METADATA"] == "1"))
    func installedProtocolHandshakeDoesNotCreateOrPrompt() async throws {
        let connection = DSHACPConnection(executable: try LocalCLIOptions(tool: .dsh).executable(),
            directory: FileManager.default.temporaryDirectory, fullAccess: false, onEvent: { _ in })
        do {
            let metadata = try await connection.initialize()
            #expect(metadata.agentName == "deepseek-harness-acp")
            #expect(metadata.canResume)
            #expect(await connection.metadata() == nil)
            await connection.close()
        } catch { await connection.close(); throw error }
    }
    private func connection(_ fixture: DSHACPFixture, fullAccess: Bool = false,
                            permissionHandler: DSHACPConnection.PermissionHandler? = nil) -> DSHACPConnection {
        DSHACPConnection(directory: URL(fileURLWithPath: "/synthetic-workspace"), fullAccess: fullAccess,
            onEvent: { await fixture.events($0) }, permissionHandler: permissionHandler,
            write: { try await fixture.write($0) })
    }
    private var capabilities: JSONValue {
        .object(["protocolVersion": .integer(1), "agentInfo": .object(["name": .string("deepseek-harness-acp"), "version": .string("0.0.1")]),
            "agentCapabilities": .object(["sessionCapabilities": .object(["resume": .object([:])])]), "authMethods": .array([])])
    }
    private func reply(_ connection: DSHACPConnection, to request: JSONValue, result: JSONValue) async throws {
        let data = try JSONEncoder().encode(JSONValue.object(["jsonrpc": .string("2.0"),
            "id": try #require(request.object?["id"]), "result": result]))
        try await connection.receive(data + Data([10]))
    }
    private func open(_ connection: DSHACPConnection, fixture: DSHACPFixture) async throws {
        let startup = Task { try await connection.start() }
        let initialize = try await fixture.next()
        #expect(initialize.object?["method"]?.string == "initialize")
        try await reply(connection, to: initialize, result: capabilities)
        let create = try await fixture.next()
        #expect(create.object?["method"]?.string == "session/new")
        #expect(create.object?["params"]?.object?["mcpServers"] == .array([]))
        try await reply(connection, to: create, result: .object(["sessionId": .string("session-1"), "configOptions": .array([])]))
        _ = try await startup.value
    }

    @Test func initializeDoesNotCreateSessionAndResumeNeverPretendsToReplayHistory() async throws {
        let fixture = DSHACPFixture()
        let client = self.connection(fixture)
        let startup = Task { try await client.initialize() }
        let request = try await fixture.next()
        #expect(request.object?["method"]?.string == "initialize")
        try await reply(client, to: request, result: capabilities)
        let info = try await startup.value
        #expect(info.canResume && !info.canLoadHistory)
        #expect(await fixture.queued() == 0)
        #expect(await client.metadata() == nil)
        let resume = Task { try await client.start(resumeID: "persisted-session") }
        let next = try await fixture.next()
        #expect(next.object?["method"]?.string == "session/resume")
        #expect(next.object?["params"]?.object?["sessionId"]?.string == "persisted-session")
        try await reply(client, to: next, result: .object(["configOptions": .array([])]))
        let metadata = try await resume.value
        #expect(metadata.sessionID == "persisted-session" && metadata.modes.isEmpty)
        #expect(await fixture.observed() == [.init("session", id: "persisted-session")])
        await client.close()
    }

    @Test func splitUTF8ToolUpdatesAndCompletionAreCorrelatedToThePrompt() async throws {
        let fixture = DSHACPFixture()
        let live = connection(fixture)
        try await open(live, fixture: fixture)
        let sending = Task { try await live.send("合成提示词") }
        let prompt = try await fixture.next()
        #expect(prompt.object?["method"]?.string == "session/prompt")
        let update = JSONValue.object(["jsonrpc": .string("2.0"), "method": .string("session/update"),
            "params": .object(["sessionId": .string("session-1"), "update": .object([
                "sessionUpdate": .string("agent_message_chunk"), "messageId": .string("answer"),
                "content": .object(["type": .string("text"), "text": .string("完成中文")])])])])
        let bytes = try JSONEncoder().encode(update) + Data([10])
        for byte in bytes { try await live.receive(Data([byte])) }
        #expect(!(await fixture.observed()).contains(.init("complete")))
        try await reply(live, to: prompt, result: .object(["stopReason": .string("end_turn")]))
        try await sending.value
        #expect(await fixture.observed() == [.init("session", id: "session-1"),
            .init("assistant_delta", id: "answer", text: "完成中文"), .init("complete")])
        var titles: [String: String] = [:]
        let first = try DSHACPProtocol.events(["sessionUpdate": .string("tool_call"), "toolCallId": .string("t"),
            "title": .string("read"), "status": .string("in_progress")], toolTitles: &titles)
        let second = try DSHACPProtocol.events(["sessionUpdate": .string("tool_call_update"), "toolCallId": .string("t"),
            "status": .string("failed")], toolTitles: &titles)
        #expect(first.first?.text == "read\nin_progress" && second.first?.text == "read\nfailed")
        #expect(try DSHACPProtocol.events(["sessionUpdate": .string("agent_thought_chunk")], toolTitles: &titles).isEmpty)
        await live.close()
    }

    @Test func opaqueConfigurationOptionsAreValidatedAndMissingEffortNeverFallsBack() async throws {
        let config: JSONValue = .array([.object(["id": .string("model"), "name": .string("Model"),
            "type": .string("select"), "currentValue": .string("opaque/model:v1"), "options": .array([
                .object(["group": .string("provider"), "options": .array([
                    .object(["value": .string("opaque/model:v1"), "name": .string("One")])])])])])])
        let parsed = try DSHACPProtocol.configOptions(config)
        #expect(parsed.first?.choices == [.init(value: "opaque/model:v1", name: "One")])
        let fixture = DSHACPFixture(), client = connection(fixture)
        try await open(client, fixture: fixture)
        do { try await client.send("do not send", effort: "high"); Issue.record("Unadvertised effort was accepted") }
        catch { }
        #expect(await fixture.queued() == 0)
        await client.close()
    }

    @Test func permissionDefaultsRejectAndUnknownApprovalCannotProduceSuccess() async throws {
        let fixture = DSHACPFixture(), client = connection(fixture)
        try await open(client, fixture: fixture)
        let sending = Task { try await client.send("synthetic") }
        let prompt = try await fixture.next()
        let params: JSONValue = .object(["sessionId": .string("session-1"),
            "toolCall": .object(["toolCallId": .string("t")]), "options": .array([
                .object(["optionId": .string("allow"), "name": .string("Allow"), "kind": .string("allow_once")]),
                .object(["optionId": .string("reject"), "name": .string("Reject"), "kind": .string("reject_once")])])])
        try await client.receive(try JSONEncoder().encode(JSONValue.object(["jsonrpc": .string("2.0"),
            "id": .string("approval-1"), "method": .string("session/request_permission"), "params": params])) + Data([10]))
        let rejected = try await fixture.next()
        #expect(rejected.object?["result"]?.object?["outcome"]?.object?["optionId"]?.string == "reject")
        let unknown: JSONValue = .object(["sessionId": .string("session-1"),
            "toolCall": .object(["toolCallId": .string("t")]), "options": .array([
                .object(["optionId": .string("forever"), "name": .string("Approve"), "kind": .string("allow_always")])])])
        try await client.receive(try JSONEncoder().encode(JSONValue.object(["jsonrpc": .string("2.0"),
            "id": .integer(99), "method": .string("session/request_permission"), "params": unknown])) + Data([10]))
        let cancelled = try await fixture.next()
        #expect(cancelled.object?["result"]?.object?["outcome"]?.object?["outcome"]?.string == "cancelled")
        try await reply(client, to: prompt, result: .object(["stopReason": .string("end_turn")]))
        do { try await sending.value; Issue.record("Unknown approval was reported successful") } catch { }
        #expect(!(await fixture.observed()).contains(.init("complete")))
        await client.close()
    }

    @Test func cancellationStopReasonsAndFrameBoundsCannotProduceSuccess() async throws {
        let fixture = DSHACPFixture(), client = connection(fixture)
        try await open(client, fixture: fixture)
        let sending = Task { try await client.send("synthetic") }
        let prompt = try await fixture.next()
        await client.cancel()
        let cancel = try await fixture.next()
        #expect(cancel.object?["method"]?.string == "session/cancel" && cancel.object?["id"] == nil)
        try await reply(client, to: prompt, result: .object(["stopReason": .string("end_turn")]))
        do { try await sending.value; Issue.record("Cancelled turn was reported successful") } catch { }
        for reason in ["cancelled", "max_tokens", "refusal", "future_reason"] {
            #expect(DSHACPProtocol.completion(.object(["stopReason": .string(reason)]),
                cancelled: false, protocolIssue: false).kind == "error")
        }
        do { try await client.receive(Data(repeating: 65, count: DSHACPProtocol.frameLimit + 1)); Issue.record("Oversized frame accepted") }
        catch { }
        await client.close()
    }
}
