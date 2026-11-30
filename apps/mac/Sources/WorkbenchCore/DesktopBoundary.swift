import Foundation
import CryptoKit
import Security

/// The business bridge is an intent channel, never a command or terminal channel.
public struct DesktopOriginPolicy: Sendable {
    public let origin: URL
    public let development: Bool
    public init(origin: URL, development: Bool = false) throws {
        guard origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
              origin.path.isEmpty || origin.path == "/", let host = origin.host, !host.isEmpty,
              origin.scheme == "https" || (development && origin.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host)) else { throw WorkbenchError.invalid("Web origin requires HTTPS; explicit development allows loopback only") }
        self.origin = origin; self.development = development
    }
    public func allows(_ url: URL) -> Bool {
        url.user == nil && url.password == nil && url.scheme == origin.scheme && url.host == origin.host &&
            (url.port ?? (url.scheme == "https" ? 443 : 80)) == (origin.port ?? (origin.scheme == "https" ? 443 : 80))
    }
    public var serializedOrigin: String {
        var value = URLComponents(); value.scheme = origin.scheme; value.host = origin.host
        if let port = origin.port, port != (origin.scheme == "https" ? 443 : 80) { value.port = port }
        return value.url!.absoluteString
    }
    public func executionMessage(_ body: Any, source: URL, topFrame: Bool) throws -> ExecutionIntent {
        guard let value = body as? [String: Any], Set(value.keys) == ["run_id", "action"],
              let id = value["run_id"] as? String, let raw = value["action"] as? String,
              let action = ExecutionAction(rawValue: raw) else { throw WorkbenchError.invalid("Only run_id and action are accepted") }
        return try .webMessage(runID: id, action: action, sourceOrigin: source, allowedOrigin: origin, isTopFrame: topFrame, development: development)
    }
}

public enum TerminalBoundary {
    public static func link(_ string: String) throws -> URL {
        guard string.utf8.count <= 4096, let url = URL(string: string), ["https", "http"].contains(url.scheme ?? ""),
              url.host != nil, url.user == nil, url.password == nil else { throw WorkbenchError.permission("Only explicit HTTP(S) links may open outside the terminal") }
        return url
    }
    public static func resize(columns: Int, rows: Int) throws -> (UInt16, UInt16) {
        guard (2...1000).contains(columns), (2...1000).contains(rows) else { throw WorkbenchError.invalid("Terminal dimensions") }
        return (UInt16(columns), UInt16(rows))
    }
    public static func binary(_ value: String) throws -> Data {
        guard value.utf8.count <= 65_536, value.unicodeScalars.allSatisfy({ $0.value <= 255 }) else { throw WorkbenchError.invalid("Binary terminal input") }
        return Data(value.unicodeScalars.map { UInt8($0.value) })
    }
}

public struct LoginHandoffProof: Sendable {
    public let verifier: String
    public var challenge: String { Self.urlBase64(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    public init() throws {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw WorkbenchError.unavailable("Secure random unavailable") }
        verifier = Self.urlBase64(Data(bytes))
    }
    private static func urlBase64(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}

public struct DeviceEnrollmentFile: Decodable, Sendable {
    public let credential: DeviceCredential
    public init(data: Data, now: Date = Date()) throws {
        guard data.count <= 16_384, let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(value.keys) == ["account_id", "device_id", "token", "expires_at"],
              let account = value["account_id"] as? String, let device = value["device_id"] as? String,
              let token = value["token"] as? String, let timestamp = value["expires_at"] as? String else { throw WorkbenchError.invalid("Device credential JSON fields") }
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expiry = formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp)
        guard let expiry, expiry > now, token.count <= 8192 else { throw WorkbenchError.invalid("Device credential expired") }
        try Identifiers.requireUUID7(account)
        credential = try DeviceCredential(accountID: account, deviceID: device, token: token, expiresAt: expiry)
    }
    public init(from decoder: Decoder) throws { throw WorkbenchError.invalid("Use the bounded enrollment file parser") }
}
