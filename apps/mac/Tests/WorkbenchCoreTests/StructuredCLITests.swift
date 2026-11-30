import Foundation
import Testing
@testable import WorkbenchCore

private final class DeactivationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    func add(_ value: String) { lock.lock(); events.append(value); lock.unlock() }
    func values() -> [String] { lock.lock(); defer { lock.unlock() }; return events }
}

@Suite struct StructuredCLITests {
    @Test func concurrentAndLateRevocationCannotClearNewEnrollment() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try DurableStore(url: root.appendingPathComponent("account.sqlite"))
        let credential = try DeviceCredential(accountID: Identifiers.uuid7(), deviceID: Identifiers.uuid7(), token: "synthetic-only", expiresAt: Date().addingTimeInterval(3600))
        let counter = DeactivationCounter()
        let account = AccountSession(credential: credential, store: store, load: { credential }, clear: { counter.add("clear") })
        account.onDeactivate { counter.add("callback"); try? await Task.sleep(for: .milliseconds(30)) }
        async let first: Void = account.deactivate(reason: "first")
        async let second: Void = account.deactivate(reason: "second")
        _ = try await (first, second)
        #expect(counter.values() == ["clear", "callback"])
        #expect(throws: (any Error).self) { try account.credential() }
        try store.reactivateAccount(credential.accountID)
        try await account.deactivate(reason: "late_old_response")
        #expect(try store.accountIsActive(credential.accountID))
        #expect(counter.values() == ["clear", "callback"])
    }
    @Test func documentedEventsAndResumeArePreserved() throws {
        let session = UUID().uuidString
        let codex = try StructuredCLI.events(line: Data("{\"type\":\"thread.started\",\"thread_id\":\"\(session)\"}".utf8), tool: .codex)
        #expect(codex == [.init("session", id: session)])
        let message = try StructuredCLI.events(line: Data(#"{"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"你好"}}"#.utf8), tool: .codex)
        #expect(message == [.init("assistant", id: "item_1", text: "你好")])
        let claude = try StructuredCLI.events(line: Data(#"{"type":"assistant","message":{"id":"msg_1","content":[{"type":"thinking","thinking":"not chat"},{"type":"text","text":"完成"}]}}"#.utf8), tool: .claude)
        #expect(claude == [.init("assistant", id: "msg_1:1", text: "完成")])
        let args = try StructuredCLI.arguments(options: LocalCLIOptions(tool: .codex), conversationID: Identifiers.uuid7(), resumeID: session)
        #expect(args.suffix(3) == ["resume", session, "-"])
        #expect(args.contains("--dangerously-bypass-approvals-and-sandbox"))
        let bounded = try StructuredCLI.arguments(options: LocalCLIOptions(tool: .codex, fullAccess: false), conversationID: Identifiers.uuid7(), resumeID: nil)
        #expect(bounded.contains("read-only")); #expect(!bounded.contains("--dangerously-bypass-approvals-and-sandbox"))
        #expect(throws: (any Error).self) { try StructuredCLI.arguments(options: LocalCLIOptions(tool: .shell), conversationID: Identifiers.uuid7(), resumeID: nil) }
        #expect(throws: (any Error).self) { try NativeAgentBridgeRequest.decode(["id": UUID().uuidString, "op": "send", "command": "unexpected"] as [String: Any]) }
    }
    @Test func conversationHistoryIsScopedAndRestartDoesNotReplay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try DurableStore(url: root.appendingPathComponent("history.sqlite"))
        let a = try ConversationCatalog(store: store, accountID: "a", deviceID: "one")
        let b = try ConversationCatalog(store: store, accountID: "b", deviceID: "one")
        let record = LocalConversation(title: "本地会话", tool: "codex", workspace: root.path)
        try a.save(record); try a.saveMessageData(Data("history".utf8), id: record.id)
        #expect(try b.record(record.id) == nil); #expect(try b.messageData(record.id) == nil)
        let restart = try ConversationCatalog(store: store, accountID: "a", deviceID: "one")
        #expect(try restart.record(record.id)?.state == .interrupted)
        #expect(try restart.messageData(record.id) == Data("history".utf8))
        #expect(try ConversationCatalog(store: store, accountID: "a", deviceID: "two").all().isEmpty)
    }
    @Test func additionalToolsKeepOpaqueIDsAndRequireFinalEvents() throws {
        let dshID = "session-019a0000-0000-7000-8000-000000000001"
        let dsh = try StructuredCLI.events(line: Data("{\"type\":\"session\",\"sessionId\":\"\(dshID)\"}".utf8), tool: .dsh)
        #expect(dsh == [.init("session", id: dshID)])
        let options = LocalCLIOptions(tool: .dsh)
        // Preserve readable history, but do not launch flags absent from the installed DSH protocol.
        #expect(throws: (any Error).self) { try StructuredCLI.arguments(options: options, conversationID: Identifiers.uuid7(), resumeID: nil) }
        #expect(throws: (any Error).self) { try StructuredCLI.arguments(options: options, conversationID: Identifiers.uuid7(), resumeID: dshID) }
        let agy = try StructuredCLI.events(line: Data(#"{"event":"result","result":{"conversation_id":"conversation-1","status":"SUCCESS","response":"完成"}}"#.utf8), tool: .antigravity)
        #expect(agy.contains(.init("assistant", id: "response", text: "完成"))); #expect(agy.last == .init("complete"))
        let payload = try JSONDecoder().decode(JSONValue.self, from: StructuredCLI.input("中文\n\"任务\"", tool: .antigravity))
        #expect(payload.object?["message"]?.object?["content"]?.string == "中文\n\"任务\"")
        #expect(try StructuredCLI.events(line: Data(#"{"type":"agent_end"}"#.utf8), tool: .piagent).isEmpty)
        #expect(try StructuredCLI.events(line: Data(#"{"type":"agent_settled","aborted":false}"#.utf8), tool: .piagent) == [.init("complete")])
        #expect(try StructuredCLI.events(line: Data(#"{"type":"agent_settled","aborted":true}"#.utf8), tool: .piagent).first?.kind == "error")
    }
}
