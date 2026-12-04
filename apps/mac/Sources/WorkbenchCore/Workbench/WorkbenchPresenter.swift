import Foundation

@MainActor public protocol WorkbenchPresenter: AnyObject {
    func chooseUpload(newAsset: Bool, audience: String) throws -> URL?
    func chooseExport(versionID: String) throws -> URL?
    func chooseImport() throws -> [URL]?
    func reveal(_ url: URL)
}
