import Foundation
import Security
import LocalAuthentication
import Darwin
import CryptoKit

public struct DeviceCredential: Codable, Sendable, Equatable {
    public let accountID: String
    public let deviceID: String
    public let token: String
    public let expiresAt: Date
    public init(accountID: String, deviceID: String, token: String, expiresAt: Date) throws {
        try Identifiers.requireUUID7(deviceID)
        guard !accountID.isEmpty, !token.isEmpty, !token.contains("\n"), !token.contains("\r") else { throw WorkbenchError.invalid("Credential") }
        self.accountID = accountID; self.deviceID = deviceID; self.token = token; self.expiresAt = expiresAt
    }
}

/// Keychain writes happen only after the host's explicitly authorized registration
/// or sign-out action. Merely constructing this type does not change credentials.
public final class DeviceCredentialStore: @unchecked Sendable {
    private let service: String
    private let accessGroup: String?
    public init(service: String, accessGroup: String? = nil) { self.service = service; self.accessGroup = accessGroup }
    /// Ordinary foreground credentials never use the Agent's shared access group.
    /// Origin scoping prevents restoring one server's token into another server.
    public static func foreground(service: String, bundleID: String, backendOrigin: URL, allowLoopbackHTTP: Bool = false) throws -> DeviceCredentialStore {
        let origin = try NativeLoginTransaction.validatedOrigin(backendOrigin, allowLoopbackHTTP: allowLoopbackHTTP)
        guard !service.isEmpty, !bundleID.isEmpty else { throw WorkbenchError.invalid("Native credential scope") }
        let digest = SHA256.hash(data: Data(origin.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return DeviceCredentialStore(service: service + ".foreground." + bundleID + "." + digest, accessGroup: nil)
    }
    func query(_ accountID: String) -> [String: Any] {
        var result: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: accountID]
        if let accessGroup { result[kSecAttrAccessGroup as String] = accessGroup }
        return result
    }
    public func save(_ credential: DeviceCredential) throws {
        let bytes = try JSONEncoder().encode(credential)
        let attributes: [String: Any] = [kSecValueData as String: bytes, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query(credential.accountID) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(credential.accountID).merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw WorkbenchError.permission("Keychain status \(status)") }
    }
    public func load(accountID: String) throws -> DeviceCredential? {
        var request = query(accountID)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext(); context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw WorkbenchError.permission("Keychain status \(status)") }
        return try JSONDecoder().decode(DeviceCredential.self, from: data)
    }
    public func delete(accountID: String) throws {
        let status = SecItemDelete(query(accountID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw WorkbenchError.permission("Keychain status \(status)") }
    }
}

public struct WorkspaceBookmark: Codable, Sendable {
    public let accountID: String
    public let projectID: String
    public let data: Data
    public static func create(directory: URL, accountID: String, projectID: String) throws -> Self {
        try Identifiers.requireUUID7(projectID)
        return Self(accountID: accountID, projectID: projectID, data: try directory.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
    }
    public func resolve() throws -> SecurityScopedDirectory {
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw WorkbenchError.permission("Bookmark stale; explicit directory selection required") }
        return try SecurityScopedDirectory(url: url)
    }
}

public final class SecurityScopedDirectory {
    public let url: URL
    private let active: Bool
    fileprivate init(url: URL) throws {
        self.url = url
        active = url.startAccessingSecurityScopedResource()
        guard active else { throw WorkbenchError.permission("Directory scope unavailable") }
    }
    deinit { if active { url.stopAccessingSecurityScopedResource() } }
}

public enum WorkspacePreflight {
    public static func inspect(_ root: URL, pairedRoots: [URL], otherSynchronizerRoots: [URL] = []) throws {
        guard root.isFileURL else { throw WorkbenchError.invalid("Local file URL required") }
        let canonical = root.standardizedFileURL.resolvingSymlinksInPath()
        guard canonical.path == root.standardizedFileURL.path else { throw WorkbenchError.invalid("Symlink root unsupported") }
        let values = try canonical.resourceValues(forKeys: [.isDirectoryKey, .isVolumeKey, .volumeIsLocalKey, .isPackageKey])
        guard values.isDirectory == true, values.isPackage != true, values.volumeIsLocal == true, values.isVolume != true else {
            throw WorkbenchError.unavailable("Pair an ordinary local directory, not a package, network volume or volume root")
        }
        for existing in pairedRoots {
            let path = existing.standardizedFileURL.resolvingSymlinksInPath().path
            guard !contains(path, canonical.path), !contains(canonical.path, path) else { throw WorkbenchError.conflict("Nested or duplicate pairing") }
        }
        let cloudRoots = ["Library/CloudStorage", "Library/Mobile Documents"].map { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent($0) }
        for managed in otherSynchronizerRoots + cloudRoots {
            guard !contains(managed.standardizedFileURL.resolvingSymlinksInPath().path, canonical.path) else { throw WorkbenchError.unavailable("Directory managed by another synchronizer") }
        }
        // Resolve Git's real root, including .git files used by worktrees. Never
        // upload a code worktree as an ordinary document directory.
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", canonical.path, "rev-parse", "--show-toplevel"]
        let output = Pipe(); process.standardOutput = output; process.standardError = FileHandle.nullDevice
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": FileManager.default.homeDirectoryForCurrentUser.path, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        try process.run(); let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        if process.terminationStatus == 0, !data.isEmpty { throw WorkbenchError.unavailable("Git worktree uses Git as authority") }
    }
    static func contains(_ root: String, _ path: String) -> Bool { path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
}
