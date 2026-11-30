import Foundation

public struct NativeAssetDownload: Sendable {
    public let file: URL
    public let mimeType: String
    public let fileName: String
    public let byteCount: Int64
}

extension BackendClient {
    /// A fixed asset path, native authorization and bounded streaming. No credentials
    /// or arbitrary response headers are returned to JavaScript.
    public func downloadAsset(versionID: String, directory: URL, maximumBytes: Int64) async throws -> NativeAssetDownload {
        try Identifiers.requireUUID7(versionID)
        guard maximumBytes > 0, maximumBytes <= 4_294_967_296 else { throw WorkbenchError.invalid("Asset download limit") }
        try FileDurability.makePrivateDirectory(directory)
        let request = try makeRequest(method: "GET", path: ["assets", "versions", versionID, "download"], query: [URLQueryItem(name: "inline", value: "true")])
        return try await streamedAsset(request, versionID: versionID, directory: directory, maximumBytes: maximumBytes)
    }
}
