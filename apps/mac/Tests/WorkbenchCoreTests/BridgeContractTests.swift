import Foundation
import Testing
@testable import WorkbenchCore

struct BridgeContractTests {
    @Test func everyContractRequestDecodesAtTheNativeBoundary() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        for channel in ["workbench", "agentSession"] {
            let url = root.appendingPathComponent("contracts/bridge/v1/" + channel + ".schema.json")
            let schema = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let examples = try #require(schema["examples"] as? [[String: Any]])
            #expect(!examples.isEmpty)
            for example in examples {
                if channel == "workbench" { _ = try WorkbenchBridgeRequest.decode(example) }
                else { _ = try NativeAgentBridgeRequest.decode(example) }
            }
        }
    }
    @Test func handshakeAddsFieldsWithoutRemovingLegacyBootstrap() throws {
        let original = JSONValue.object(["actor": .object(["id": .string("local")]), "cloudConnected": .bool(false)])
        let result = try BridgeContract.bootstrap(original)
        #expect(result.object?["actor"] == original.object?["actor"])
        #expect(result.object?["cloudConnected"] == .bool(false))
        #expect(result.object?["bridgeVersion"] == .string("1.1"))
        #expect(try BridgeContract.responseEvent(channel: "agentSession") == "fde-agent-response")
    }
    @Test func unknownWritesCannotBeRetriedAsOrdinaryFailures() throws {
        let failure = BridgeContract.failure(WorkbenchError.unknownOutcome("lost response"), message: "结果未知")
        #expect(failure.code == .unknownOutcome && !failure.retryable)
        let reply = BridgeContract.errorReply(id: UUID().uuidString, failure: failure)
        #expect(reply.object?["ok"] == .bool(false))
        #expect(reply.object?["error"] == .string("结果未知"))
        #expect(reply.object?["errorCode"] == .string("unknownOutcome"))
    }
    @Test func identityChangesAreDistinctFromPermissionDenials() {
        #expect(BridgeContract.failure(WorkbenchError.permission("identity_changed：工作区身份已变化"), message: "身份变化").code == .identityChanged)
        #expect(BridgeContract.failure(WorkbenchError.permission("denied"), message: "无权执行").code == .permissionDenied)
    }
}
