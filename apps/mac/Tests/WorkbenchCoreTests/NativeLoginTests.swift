import Foundation
import Security
import Testing
@testable import WorkbenchCore

private final class LoginRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@Suite struct NativeLoginTests {
    private let origin = URL(string: "https://api.example.invalid")!
    private func transaction() throws -> NativeLoginTransaction {
        try NativeLoginTransaction(backendOrigin: origin, allowLoopbackHTTP: false, deviceName: "Synthetic Mac",
                                   state: String(repeating: "s", count: 43), verifier: String(repeating: "v", count: 43), createdAt: Date())
    }
    private func callback(_ transaction: NativeLoginTransaction) -> URL {
        URL(string: "fde-workbench://auth/callback?code=" + String(repeating: "c", count: 43) + "&state=" + transaction.state)!
    }
    @Test func pkceCallbackAndOriginStayBoundToOriginalNativeRequest() throws {
        #expect(NativeLoginTransaction.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let flow = try transaction(), url = callback(flow)
        let start = try #require(URLComponents(url: flow.authorizationURL, resolvingAgainstBaseURL: false))
        #expect(start.path == "/v1/auth/native/start")
        #expect(start.queryItems?.first { $0.name == "challenge" }?.value == NativeLoginTransaction.challenge(flow.verifier))
        #expect(!flow.authorizationURL.absoluteString.contains(flow.verifier))
        let request = try flow.exchangeRequest(callback: url)
        #expect(request.url == origin.appendingPathComponent("v1/auth/native/exchange"))
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
        #expect(Set(body.keys) == ["code", "verifier"])
        #expect(body["verifier"] == flow.verifier)
        for invalid in [
            url.absoluteString.replacingOccurrences(of: "fde-workbench:", with: "https:"),
            url.absoluteString.replacingOccurrences(of: "//auth/", with: "//other/"),
            url.absoluteString.replacingOccurrences(of: "/callback?", with: "/callback/extra?"),
            url.absoluteString + "&state=" + flow.state,
            url.absoluteString + "&token=forbidden",
            url.absoluteString + "#fragment",
            url.absoluteString.replacingOccurrences(of: flow.state, with: String(repeating: "z", count: 43))
        ] {
            #expect(throws: (any Error).self) { try flow.exchangeRequest(callback: #require(URL(string: invalid))) }
        }
        #expect(throws: (any Error).self) { try flow.code(from: url, now: flow.createdAt.addingTimeInterval(601)) }
        #expect(throws: (any Error).self) { try NativeLoginTransaction(backendOrigin: URL(string: "http://api.example.invalid")!, deviceName: "Synthetic") }
        #expect(throws: (any Error).self) { try NativeLoginTransaction(backendOrigin: URL(string: "https://api.example.invalid/other")!, deviceName: "Synthetic") }
        _ = try NativeLoginTransaction(backendOrigin: URL(string: "http://127.0.0.1:8000")!, allowLoopbackHTTP: true, deviceName: "Synthetic")
    }
    @Test func syntheticExchangeAcceptsCredentialOnceAndRejectsRedirectsExpiryAndStateBeforeTransport() async throws {
        let flow = try transaction(), url = callback(flow), count = LoginRequestCounter()
        let account = Identifiers.uuid7(), device = Identifiers.uuid7()
        let data = try JSONSerialization.data(withJSONObject: ["account_id": account, "device_id": device, "token": "synthetic-test-token", "expires_at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(300))])
        let exchange = NativeLoginExchange { request in
            count.increment()
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
        }
        let credential = try await exchange.exchange(flow, callback: url)
        #expect(credential.accountID == account && credential.deviceID == device)
        await #expect(throws: (any Error).self) { try await exchange.exchange(flow, callback: url) }
        #expect(count.value == 1)
        let rejected = NativeLoginExchange { request in
            count.increment(); return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
        }
        await #expect(throws: (any Error).self) { try await rejected.exchange(flow, callback: URL(string: url.absoluteString + "&state=duplicate")!) }
        #expect(count.value == 1)
        let redirected = NativeLoginExchange { _ in
            (data, HTTPURLResponse(url: URL(string: "https://other.invalid/v1/auth/native/exchange")!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
        }
        await #expect(throws: (any Error).self) { try await redirected.exchange(flow, callback: url) }
        for status in [302, 400, 401, 410] {
            let failed = NativeLoginExchange { request in
                (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Location": "https://other.invalid"])!)
            }
            await #expect(throws: (any Error).self) { try await failed.exchange(flow, callback: url) }
        }
        let expired = NativeLoginExchange { request in
            let bytes = try JSONSerialization.data(withJSONObject: ["account_id": account, "device_id": device, "token": "synthetic-test-token", "expires_at": "2020-01-01T00:00:00Z"])
            return (bytes, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
        }
        await #expect(throws: (any Error).self) { try await expired.exchange(flow, callback: url) }
    }
    @Test func foregroundKeychainQueriesStayPrivateAndSeparateAcrossAPIsWithoutAccessingKeychain() throws {
        let primary = try DeviceCredentialStore.foreground(service: "fixture", bundleID: "app.fixture", backendOrigin: origin)
        let same = try DeviceCredentialStore.foreground(service: "fixture", bundleID: "app.fixture", backendOrigin: URL(string: "https://api.example.invalid:443/")!)
        let other = try DeviceCredentialStore.foreground(service: "fixture", bundleID: "app.fixture", backendOrigin: URL(string: "https://other.invalid")!)
        let anotherApp = try DeviceCredentialStore.foreground(service: "fixture", bundleID: "app.other", backendOrigin: origin)
        let account = Identifiers.uuid7(), query = primary.query(account)
        #expect(query[kSecAttrAccessGroup as String] == nil)
        #expect(query[kSecAttrAccount as String] as? String == account)
        #expect(query[kSecAttrService as String] as? String == same.query(account)[kSecAttrService as String] as? String)
        #expect(query[kSecAttrService as String] as? String != other.query(account)[kSecAttrService as String] as? String)
        #expect(query[kSecAttrService as String] as? String != anotherApp.query(account)[kSecAttrService as String] as? String)
        #expect(primary.query(Identifiers.uuid7())[kSecAttrAccount as String] as? String != account)
        // The legacy shared query still requires its caller's signed-host gate.
        let shared = DeviceCredentialStore(service: "fixture", accessGroup: "ABCDEFGHIJ.fixture")
        #expect(shared.query(account)[kSecAttrAccessGroup as String] as? String == "ABCDEFGHIJ.fixture")
        #expect(shared.query(account)[kSecAttrService as String] as? String == "fixture")
    }
}
