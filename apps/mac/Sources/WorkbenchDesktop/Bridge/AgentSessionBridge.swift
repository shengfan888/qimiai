import WorkbenchCore

/// Wire translation stays in Desktop; session state and execution live in Core.
@MainActor final class DesktopChatAdapter {
    private let service: AgentSessionService
    init(catalog: @escaping () throws -> ConversationCatalog, changed: @escaping () -> Void,
         backend: @escaping () -> BackendClient? = { nil }, installer: CLIInstaller = CLIInstaller()) {
        service = AgentSessionService(catalog: catalog, changed: changed, backend: backend,
                                      installer: installer, presenter: LegacyAgentPresenter())
    }
    func handle(_ request: NativeAgentBridgeRequest) async throws -> JSONValue { try await service.handle(request) }
    func deactivate() async { await service.deactivate() }
}
