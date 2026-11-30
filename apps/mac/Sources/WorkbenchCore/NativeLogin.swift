import Foundation
import CryptoKit
import Security

/// PKCE secrets live only for this explicitly initiated native authentication.
/// Callback URLs carry a short-lived code, never the resulting device credential.
public struct NativeLoginTransaction: Sendable {
    public static let callbackScheme = "fde-workbench"
    public let authorizationURL: URL
    public let backendOrigin: URL
    let state: String
    let verifier: String
    let createdAt: Date

    public init(backendOrigin: URL, allowLoopbackHTTP: Bool = false, deviceName: String) throws {
        try self.init(backendOrigin: backendOrigin, allowLoopbackHTTP: allowLoopbackHTTP, deviceName: deviceName,
                      state: Self.randomSecret(), verifier: Self.randomSecret(), createdAt: Date())
    }
    init(backendOrigin: URL, allowLoopbackHTTP: Bool, deviceName: String, state: String, verifier: String, createdAt: Date) throws {
        self.backendOrigin = try Self.validatedOrigin(backendOrigin, allowLoopbackHTTP: allowLoopbackHTTP)
        guard Self.isURLSafe(state, length: 32...128), Self.isURLSafe(verifier, length: 43...128),
              (1...100).contains(deviceName.count), !deviceName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw WorkbenchError.invalid("Native login parameters") }
        self.state = state; self.verifier = verifier; self.createdAt = createdAt
        var components = URLComponents(url: self.backendOrigin.appendingPathComponent("v1/auth/native/start"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "state", value: state), URLQueryItem(name: "challenge", value: Self.challenge(verifier)), URLQueryItem(name: "device_name", value: deviceName)]
        guard let url = components.url else { throw WorkbenchError.invalid("Native login URL") }
        authorizationURL = url
    }
    static func validatedOrigin(_ url: URL, allowLoopbackHTTP: Bool) throws -> URL {
        let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host ?? "")
        guard let host = url.host, !host.isEmpty,
              url.scheme == "https" || (allowLoopbackHTTP && loopback && url.scheme == "http"),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { throw WorkbenchError.invalid("登录地址必须是已配置的 HTTPS API 源站。") }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.host = host.lowercased(); components.path = ""
        if (components.scheme == "https" && components.port == 443) || (components.scheme == "http" && components.port == 80) { components.port = nil }
        return components.url!
    }
    static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    private static func randomSecret() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw WorkbenchError.unavailable("无法生成安全登录请求，请重试。") }
        return base64URL(Data(bytes))
    }
    private static func base64URL(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    static func isURLSafe(_ value: String, length: ClosedRange<Int>) -> Bool { length.contains(value.utf8.count) && value.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil }

    func code(from callback: URL, now: Date = Date()) throws -> String {
        guard (0..<600).contains(now.timeIntervalSince(createdAt)) else { throw WorkbenchError.permission("本次登录已失效，请重新开始登录。") }
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              components.scheme == Self.callbackScheme, components.host == "auth", components.path == "/callback",
              components.user == nil, components.password == nil, components.port == nil, components.fragment == nil,
              let items = components.queryItems, items.count == 2,
              items.filter({ $0.name == "state" }).count == 1, items.filter({ $0.name == "code" }).count == 1,
              items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value, Self.isURLSafe(code, length: 16...512) else {
            throw WorkbenchError.permission("登录回调与本次请求不匹配，未兑换或保存凭据。")
        }
        return code
    }
    func exchangeRequest(callback: URL, now: Date = Date()) throws -> URLRequest {
        let code = try code(from: callback, now: now)
        var request = URLRequest(url: backendOrigin.appendingPathComponent("v1/auth/native/exchange"))
        request.httpMethod = "POST"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(["code": code, "verifier": verifier])
        return request
    }
}

/// No cookies, credentials, redirects, or automatic replay on an unknown outcome.
/// The exchange origin comes from the original configuration, never the callback.
public actor NativeLoginExchange {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let session: URLSession
    private let transport: Transport?
    private var attempted = false
    public init(transport: Transport? = nil) {
        self.transport = transport
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30; configuration.timeoutIntervalForResource = 45
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    public func exchange(_ transaction: NativeLoginTransaction, callback: URL) async throws -> DeviceCredential {
        guard !attempted else { throw WorkbenchError.conflict("本次登录代码已提交，请重新开始登录。") }
        let request = try transaction.exchangeRequest(callback: callback)
        try Task.checkCancellation(); attempted = true
        let data: Data, response: HTTPURLResponse
        do {
            if let transport { (data, response) = try await transport(request) }
            else {
                let result = try await session.data(for: request); data = result.0
                guard let http = result.1 as? HTTPURLResponse else { throw WorkbenchError.invalid("Native login HTTP response") }; response = http
            }
        } catch is CancellationError { throw WorkbenchError.unavailable("登录已取消；如已提交兑换，请重新登录。") }
        catch { throw WorkbenchError.unknownOutcome("未能确认登录兑换结果，请重新登录；不会重复提交同一代码。") }
        guard response.url == request.url else { throw WorkbenchError.permission("登录兑换响应源站不匹配，未保存凭据。") }
        guard response.statusCode == 200 else {
            if [400, 401, 403, 409, 410].contains(response.statusCode) { throw WorkbenchError.permission("登录代码已失效或已使用，请重新登录。") }
            throw WorkbenchError.http(response.statusCode, "native_login_exchange_rejected")
        }
        guard response.mimeType == "application/json", data.count <= 16_384 else { throw WorkbenchError.invalid("Native login credential response") }
        return try DeviceEnrollmentFile(data: data).credential
    }
}
