import WorkbenchCore

@MainActor final class DesktopWorkbenchAdapter {
    private let service: LocalWorkbenchService
    init(catalog: @escaping () throws -> LocalMaterialCatalog, client: @escaping () -> BackendClient?,
         uploads: @escaping () throws -> LocalAssetUploadQueue) {
        service = LocalWorkbenchService(catalog: catalog, client: client, uploads: uploads,
                                        presenter: LegacyWorkbenchPresenter())
    }
    func handle(_ request: WorkbenchBridgeRequest) async throws -> JSONValue { try await service.handle(request) }
}
