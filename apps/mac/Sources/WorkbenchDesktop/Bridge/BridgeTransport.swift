import Foundation
import WorkbenchCore

@MainActor enum BridgeTransport {
    static func reply(channel: String, body: [String: Any],
                      agent: ((NativeAgentBridgeRequest) async throws -> JSONValue)?,
                      workbench: ((WorkbenchBridgeRequest) async throws -> JSONValue)?) async -> JSONValue {
        let id = body["id"] as? String ?? ""
        do {
            let result: JSONValue
            switch channel {
            case "agentSession":
                guard let agent else { throw WorkbenchError.unavailable("本机会话尚未就绪") }
                result = try await agent(NativeAgentBridgeRequest.decode(body))
            case "workbench":
                guard let workbench else { throw WorkbenchError.unavailable("本地工作台尚未就绪") }
                let request = try WorkbenchBridgeRequest.decode(body)
                let value = try await workbench(request)
                result = request.op == "bootstrap" ? try BridgeContract.bootstrap(value) : value
            default: throw BridgeFailure(.invalidArgument, "未知原生桥通道")
            }
            return .object(["id": .string(id), "ok": .bool(true), "result": result])
        } catch {
            return BridgeContract.errorReply(id: id, failure: BridgeContract.failure(error, message: safeFailure(error)))
        }
    }
}
