import Foundation

public enum JSONValue: Codable, Sendable, Equatable {
    case null, bool(Bool), integer(Int64), number(Double), string(String), array([JSONValue]), object([String: JSONValue])
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode(Int64.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
    public var string: String? { if case .string(let value) = self { return value }; return nil }
    public var object: [String: JSONValue]? { if case .object(let value) = self { return value }; return nil }
    public var array: [JSONValue]? { if case .array(let value) = self { return value }; return nil }
    public var integer: Int64? { if case .integer(let value) = self { return value }; return nil }
}

public struct HTTPResponse<Value: Sendable>: Sendable {
    public let value: Value
    public let etag: String?
    public let status: Int
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

public final class BackendClient: @unchecked Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    public let accountID: String
    public let deviceID: String
    private let baseURL: URL
    private let session: URLSession
    private let credential: @Sendable () throws -> DeviceCredential
    private let transport: Transport?
    private let invalidCredential: (@Sendable (String) async -> Void)?
    private let callbackLock = NSLock()
    private var invalidationHandlers: [@Sendable (String) async -> Void] = []
    public init(baseURL: URL, allowLoopbackHTTP: Bool = false, transport: Transport? = nil, invalidCredential: (@Sendable (String) async -> Void)? = nil, credential: @escaping @Sendable () throws -> DeviceCredential) throws {
        let local = ["localhost", "127.0.0.1", "::1"].contains(baseURL.host ?? "")
        guard (baseURL.scheme == "https" || (allowLoopbackHTTP && local && baseURL.scheme == "http")), baseURL.user == nil, baseURL.password == nil, baseURL.query == nil, baseURL.fragment == nil,
              baseURL.path.isEmpty || baseURL.path == "/" else { throw WorkbenchError.invalid("Backend origin must use HTTPS (explicit loopback development exception)") }
        let initialCredential = try credential()
        self.accountID = initialCredential.accountID; self.deviceID = initialCredential.deviceID
        self.baseURL = baseURL; self.credential = credential
        self.transport = transport; self.invalidCredential = invalidCredential
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil; configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30; configuration.timeoutIntervalForResource = 120
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    public func cancelRequests() { session.invalidateAndCancel() }
    public func onCredentialInvalid(_ handler: @escaping @Sendable (String) async -> Void) { callbackLock.lock(); invalidationHandlers.append(handler); callbackLock.unlock() }
    private func handlers() -> [@Sendable (String) async -> Void] { callbackLock.lock(); defer { callbackLock.unlock() }; return invalidationHandlers }
    private func credentialInvalid(_ reason: String) async { await invalidCredential?(reason); for handler in handlers() { await handler(reason) } }

    public func request<T: Decodable & Sendable>(_ type: T.Type, method: String = "GET", path: [String], body: JSONValue? = nil, encodedBody: Data? = nil,
                                                idempotencyKey: String? = nil, ifMatch: String? = nil,
                                                query: [URLQueryItem] = []) async throws -> HTTPResponse<T> {
        let request = try makeRequest(method: method, path: path, body: body, encodedBody: encodedBody, idempotencyKey: idempotencyKey, ifMatch: ifMatch, query: query)
        let data: Data; let response: URLResponse
        do { if let transport { (data, response) = try await transport(request) } else { (data, response) = try await session.data(for: request) } }
        catch { if method != "GET" { throw WorkbenchError.unknownOutcome("HTTP write interrupted; reconcile with original idempotency key") }; throw error }
        guard let http = response as? HTTPURLResponse else { throw WorkbenchError.invalid("Non-HTTP response") }
        guard (200..<300).contains(http.statusCode) else {
            // Do not include response bodies that could contain a token or customer text.
            let problem = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object
            let suppliedCode = problem?["code"]?.string ?? "backend_rejected"
            let code = suppliedCode.range(of: "^[a-z0-9_]{1,100}$", options: .regularExpression) != nil ? suppliedCode : "backend_rejected"
            if http.statusCode == 401 || (http.statusCode == 403 && ["device_unavailable", "identity_inactive", "device_internal_only"].contains(code)) { await credentialInvalid(code) }
            throw WorkbenchError.http(http.statusCode, code)
        }
        guard data.count <= 32 * 1_048_576 else { throw WorkbenchError.invalid("JSON response limit") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: string) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            guard let date = formatter.date(from: string) else { throw WorkbenchError.invalid("UTC timestamp") }; return date
        }
        return HTTPResponse(value: try decoder.decode(type, from: data), etag: http.value(forHTTPHeaderField: "ETag"), status: http.statusCode)
    }

    /// Used only after WorkbenchCloudRequest validates the local UI request. Non-success
    /// replies expose a bounded code, never backend text or credential-bearing bodies.
    public func workbenchRequest(_ request: WorkbenchCloudRequest) async throws -> HTTPResponse<JSONValue> {
        let native = try makeRequest(method: request.method, path: request.path, body: request.body, idempotencyKey: request.key, ifMatch: request.revision, query: request.query)
        let data: Data; let response: HTTPURLResponse
        do {
            if let transport { (data, response) = try await transport(native) }
            else { let result = try await session.data(for: native); data = result.0; guard let http = result.1 as? HTTPURLResponse else { throw WorkbenchError.invalid("Non-HTTP response") }; response = http }
        } catch { if request.method != "GET" { throw WorkbenchError.unknownOutcome("HTTP write interrupted; reconcile with original idempotency key") }; throw error }
        guard data.count <= 32 * 1_048_576 else { throw WorkbenchError.invalid("JSON response limit") }
        let value = data.isEmpty ? JSONValue.null : (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        if !(200..<300).contains(response.statusCode) {
            let raw = value.object?["code"]?.string ?? "backend_rejected"
            let code = raw.range(of: "^[a-z0-9_]{1,100}$", options: .regularExpression) != nil ? raw : "backend_rejected"
            if response.statusCode == 401 || (response.statusCode == 403 && ["device_unavailable", "identity_inactive", "device_internal_only"].contains(code)) { await credentialInvalid(code) }
            return HTTPResponse(value: .object(["code": .string(code)]), etag: nil, status: response.statusCode)
        }
        return HTTPResponse(value: value, etag: response.value(forHTTPHeaderField: "ETag"), status: response.statusCode)
    }

    func streamedAsset(_ request: URLRequest, versionID: String, directory: URL, maximumBytes: Int64) async throws -> NativeAssetDownload {
        let file = directory.appendingPathComponent(UUID().uuidString + ".download")
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw WorkbenchError.unavailable("Cannot prepare download") }
        let output = try FileHandle(forWritingTo: file); var complete = false
        defer { try? output.close(); if !complete { try? FileManager.default.removeItem(at: file) } }
        func validate(_ response: HTTPURLResponse) throws {
            guard (200..<300).contains(response.statusCode) else { throw WorkbenchError.http(response.statusCode, "asset_download_rejected") }
            guard response.expectedContentLength <= maximumBytes else { throw WorkbenchError.unavailable("preview_too_large：文件超过预览限制，请使用下载到本机") }
        }
        var response: HTTPURLResponse; var count: Int64 = 0
        do {
            if let transport {
                let result = try await transport(request); response = result.1; try validate(response)
                guard result.0.count <= maximumBytes else { throw WorkbenchError.unavailable("preview_too_large：文件超过下载限制") }
                try output.write(contentsOf: result.0); count = Int64(result.0.count)
            } else {
                let (bytes, received) = try await session.bytes(for: request)
                guard let http = received as? HTTPURLResponse else { throw WorkbenchError.invalid("Non-HTTP asset response") }; response = http; try validate(response)
                var buffer = Data(); buffer.reserveCapacity(65_536)
                for try await byte in bytes {
                    try Task.checkCancellation(); count += 1
                    guard count <= maximumBytes else { throw WorkbenchError.unavailable("preview_too_large：文件超过下载限制") }
                    buffer.append(byte)
                    if buffer.count == 65_536 { try output.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) }
                }
                if !buffer.isEmpty { try output.write(contentsOf: buffer) }
            }
        } catch WorkbenchError.http(let status, let code) {
            if status == 401 { await credentialInvalid(code) }; throw WorkbenchError.http(status, code)
        }
        guard response.expectedContentLength < 0 || response.expectedContentLength == count else { throw WorkbenchError.invalid("Asset response length mismatch") }
        try output.synchronize()
        let raw = response.mimeType?.lowercased() ?? "application/octet-stream"
        let types: [String: String] = ["application/pdf": "pdf", "text/plain": "txt", "text/markdown": "md", "text/csv": "csv", "image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp", "audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/wav": "wav", "audio/x-wav": "wav", "video/mp4": "mp4", "video/quicktime": "mov", "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx", "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx"]
        let mime = types[raw] == nil ? "application/octet-stream" : raw
        complete = true
        return NativeAssetDownload(file: file, mimeType: mime, fileName: "asset-" + versionID + "." + (types[mime] ?? "bin"), byteCount: count)
    }

    public func makeRequest(method: String, path: [String], body: JSONValue? = nil, encodedBody: Data? = nil, idempotencyKey: String? = nil, ifMatch: String? = nil, query: [URLQueryItem] = []) throws -> URLRequest {
        guard ["GET", "POST", "PATCH", "PUT", "DELETE"].contains(method), !path.isEmpty,
              path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\\") && !$0.contains("\0") }) else { throw WorkbenchError.invalid("Request path or method") }
        if method != "GET" {
            guard let idempotencyKey, (8...200).contains(idempotencyKey.count), idempotencyKey.utf8.count <= 200,
                  !idempotencyKey.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw WorkbenchError.invalid("All writes require a bounded Idempotency-Key") }
        }
        let sequencedSnapshot = method == "PUT" && path.count == 3 && path[0] == "agent-sessions" && path[2] == "snapshot" && (try? Identifiers.requireUUID7(path[1])) != nil
        if ["PATCH", "PUT", "DELETE"].contains(method) && ifMatch == nil && !sequencedSnapshot { throw WorkbenchError.invalid("Modification requires If-Match") }
        if let ifMatch, ifMatch.contains("\n") || ifMatch.contains("\r") { throw WorkbenchError.invalid("If-Match header") }
        let device = try credential()
        guard device.expiresAt > Date(), device.accountID == accountID, device.deviceID == deviceID else { throw WorkbenchError.permission("Device credential expired or account changed; create a new account-bound client") }
        var url = baseURL.appendingPathComponent("v1")
        for component in path { url.appendPathComponent(component) }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(device.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        request.setValue(ifMatch, forHTTPHeaderField: "If-Match")
        guard body == nil || encodedBody == nil else { throw WorkbenchError.invalid("Supply JSON or encoded JSON bytes, not both") }
        if let encodedBody {
            // Durable outboxes may retain the original wire bytes for exact retries.
            // Existing JSON callers keep their original encoding behavior.
            request.httpBody = encodedBody; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let body {
            request.httpBody = try JSONEncoder().encode(body); request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    func download(request: URLRequest, expectedSHA256: String, into directory: URL) async throws -> URL {
        let temporary: URL; let response: URLResponse
        if let transport {
            let (bytes, http) = try await transport(request); response = http
            try FileDurability.makePrivateDirectory(directory)
            temporary = directory.appendingPathComponent(Identifiers.uuid7() + ".response")
            try FileDurability.writeAtomically(bytes, to: temporary)
        } else { (temporary, response) = try await session.download(for: request) }
        defer { try? FileManager.default.removeItem(at: temporary) }
        if let response = response as? HTTPURLResponse, response.statusCode == 401 { await credentialInvalid("device_invalid") }
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              try FileDurability.sha256(temporary) == expectedSHA256 else { throw WorkbenchError.conflict("Download status/hash mismatch") }
        try FileDurability.makePrivateDirectory(directory)
        let destination = directory.appendingPathComponent(Identifiers.uuid7() + ".download")
        try FileManager.default.copyItem(at: temporary, to: destination)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        let handle = try FileHandle(forWritingTo: destination); defer { try? handle.close() }
        try FileDurability.synchronize(handle.fileDescriptor); try FileDurability.synchronizeDirectory(directory)
        return destination
    }

    public func execution(runID: String) async throws -> ExecutionRun {
        try Identifiers.requireUUID7(runID)
        return try await request(ExecutionRun.self, path: ["executions", runID]).value
    }
    public func binding(id: String) async throws -> ExecutionBinding {
        try Identifiers.requireUUID7(id)
        return try await request(ExecutionBinding.self, path: ["bindings", id]).value
    }
    /// A closed DTO intentionally prevents uploading terminal bytes, transcript,
    /// prompts, arbitrary CLI output, cwd or environment variables.
    public func observe(runID: String, revision: Int, observation: ExecutionObservation, key: String) async throws -> JSONValue {
        try Identifiers.requireUUID7(runID)
        let body = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(observation))
        return try await request(JSONValue.self, method: "POST", path: ["executions", runID, "observations"], body: body, idempotencyKey: key, ifMatch: String(revision)).value
    }
}
