import Foundation
import WorkbenchCore

private final class IPCReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }
    func finish(_ result: Result<Data, Error>) { lock.lock(); let pending = continuation; continuation = nil; lock.unlock(); pending?.resume(with: result) }
}
@MainActor final class NativeAgentClient {
    private let connection: NSXPCConnection
    init(configuration: DesktopConfiguration) throws {
        guard configuration.signingBlock == nil, let team = configuration.teamID, let service = configuration.machService else { throw WorkbenchError.permission(configuration.signingBlock ?? "Missing Agent identity") }
        connection = try SignedAgentConnection.connect(machServiceName: service, expectedAgent: SignedPeerPolicy(teamID: team, bundleID: configuration.agentBundleID))
    }
    deinit { connection.invalidate() }
    func call(timeout: Duration = .seconds(20), _ operation: @escaping (WorkbenchAgentProtocol, @escaping (Data?, NSError?) -> Void) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let reply = IPCReply(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in reply.finish(.failure(error)) }) as? WorkbenchAgentProtocol else { reply.finish(.failure(WorkbenchError.unavailable("Agent proxy unavailable"))); return }
            operation(proxy) { data, error in
                if let error { reply.finish(.failure(error)) }
                else if let data { reply.finish(.success(data)) }
                else { reply.finish(.failure(WorkbenchError.unavailable("Agent returned no reply"))) }
            }
            Task { try? await Task.sleep(for: timeout); reply.finish(.failure(WorkbenchError.unavailable("后台 Agent 未响应。请在系统设置中检查登录项。"))) }
        }
    }
    func snapshot() async throws -> NativeAgentSnapshot { try JSONDecoder().decode(NativeAgentSnapshot.self, from: await call { $0.desktopStatus(withReply: $1) }) }
    func sources() async throws -> NativeCaptureSources { try JSONDecoder().decode(NativeCaptureSources.self, from: await call { $0.captureSources(withReply: $1) }) }
    func pair(_ request: NativePairingRequest) async throws { let data = try JSONEncoder().encode(request); _ = try await call { $0.pairWorkspace(data, withReply: $1) } }
    func restore(_ request: NativeConflictRestoreRequest) async throws { let data = try JSONEncoder().encode(request); _ = try await call { $0.restoreConflict(data, withReply: $1) } }
    func permission(_ kind: NativePermissionKind) async throws { let data = try JSONEncoder().encode(NativePermissionRequest(kind: kind)); _ = try await call { $0.requestCapturePermission(data, withReply: $1) } }
    func start(_ request: NativeRecordingRequest) async throws { let data = try JSONEncoder().encode(request); _ = try await call { $0.startRecording(data, withReply: $1) } }
    func pause(_ id: String) async throws { _ = try await call { $0.pauseRecording(id, withReply: $1) } }
    func stop(_ id: String) async throws { _ = try await call { $0.stopRecording(id, withReply: $1) } }
    func markRecording(_ id: String, text: String) async throws -> RecordingMarker {
        let data = try JSONEncoder().encode(NativeRecordingMarkRequest(sessionID: id, text: text))
        return try JSONDecoder().decode(RecordingMarker.self, from: await call { $0.markRecording(data, withReply: $1) })
    }
    func exportRecording(_ id: String, to directory: URL) async throws -> NativeRecordingExport {
        let data = try JSONEncoder().encode(NativeRecordingExportRequest(sessionID: id, directory: directory))
        return try JSONDecoder().decode(NativeRecordingExport.self, from: await call(timeout: .seconds(3600)) { $0.exportRecording(data, withReply: $1) })
    }
    func synchronize() async throws { _ = try await call { $0.synchronizeNow(withReply: $1) } }
    func deactivate() async throws { _ = try await call { $0.deactivateAccount(withReply: $1) } }
    func prepareForUpdate() async throws { _ = try await call { $0.prepareForUpdate(withReply: $1) } }
}
