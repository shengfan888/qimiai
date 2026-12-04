import Foundation

@MainActor public protocol AgentSessionPresenter: AnyObject {
    func chooseWorkspace() throws -> URL?
    func chooseFiles() throws -> [URL]?
    func confirm(_ options: LocalCLIOptions, workspace: String) throws
    func permission(_ request: DSHACPPermissionRequest) -> String?
    func openBrowser(_ url: URL) throws
    func closeBrowsers()
}
