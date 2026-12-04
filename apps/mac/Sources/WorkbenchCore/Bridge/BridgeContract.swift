import Foundation

public enum BridgeErrorCode: String, Codable, Sendable, CaseIterable {
    case invalidArgument, notFound, conflict, needsConsent, needsLogin, notInstalled
    case unavailable, tooLarge, identityChanged, permissionDenied, cancelled, unknownOutcome
    case `internal`
}

public struct BridgeFailure: Error, Codable, Sendable {
    public let code: BridgeErrorCode
    public let message: String
    public let retryable: Bool
    public let details: [String: JSONValue]?
    public init(_ code: BridgeErrorCode, _ message: String, retryable: Bool = false,
                details: [String: JSONValue]? = nil) {
        self.code = code; self.message = message; self.retryable = retryable; self.details = details
    }
}

public enum BridgeContract {
    public static let version = "1.1"
    public static func responseEvent(channel: String) throws -> String {
        switch channel {
        case "workbench": return "fde-workbench-response"
        case "agentSession": return "fde-agent-response"
        default: throw BridgeFailure(.invalidArgument, "未知原生桥通道")
        }
    }
    public static func bootstrap(_ result: JSONValue) throws -> JSONValue {
        guard var fields = result.object else { throw BridgeFailure(.internal, "本机初始化结果无效") }
        fields["bridgeVersion"] = .string(version)
        fields["capabilities"] = .array([.string("bridge.errors.v1.1"), .string("bridge.contract.v1.1")])
        return .object(fields)
    }
    public static func failure(_ error: Error, message: String) -> BridgeFailure {
        if let failure = error as? BridgeFailure { return failure }
        if error is CancellationError { return BridgeFailure(.cancelled, "已取消") }
        let code: BridgeErrorCode
        if let error = error as? WorkbenchError {
            switch error {
            case .invalid: code = .invalidArgument
            case .conflict: code = .conflict
            case .permission(let reason):
                code = reason.contains("identity_changed") || reason.contains("账号已变化") || reason.contains("身份已变化") ? .identityChanged : .permissionDenied
            case .unavailable: code = .unavailable
            case .http(let status, _):
                switch status {
                case 401: code = .needsLogin
                case 403: code = .permissionDenied
                case 404: code = .notFound
                case 409, 412, 428: code = .conflict
                case 413: code = .tooLarge
                default: code = .unavailable
                }
            case .unknownOutcome: code = .unknownOutcome
            case .io, .database: code = .internal
            }
        } else { code = .internal }
        // An uncertain write is never advertised as safe to replay.
        return BridgeFailure(code, message, details: ["diagnosticID": .string(UUID().uuidString)])
    }
    public static func errorReply(id: String, failure: BridgeFailure) -> JSONValue {
        var fields: [String: JSONValue] = ["id": .string(id), "ok": .bool(false),
            "error": .string(failure.message), "errorCode": .string(failure.code.rawValue),
            "retryable": .bool(failure.retryable)]
        if let details = failure.details { fields["details"] = .object(details) }
        return .object(fields)
    }
}
