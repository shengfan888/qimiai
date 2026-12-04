import Foundation
import Testing
@testable import WorkbenchCore

/// An isolated URLSession protocol: these checks never reach a real API or model.
private final class ConversationSyncURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> (Data, HTTPURLResponse)
    private static let lock = NSLock()
    private static var handlers: [String: Handler] = [:]
    static func register(_ host: String, handler: Handler?) {
        lock.lock(); defer { lock.unlock() }; handlers[host] = handler
    }
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".conversation-sync.invalid") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let handler = Self.handlers[request.url!.host!]; Self.lock.unlock()
        do {
            guard let handler else { throw URLError(.resourceUnavailable) }
            var captured = request
            if captured.httpBody == nil, let stream = captured.httpBodyStream {
                stream.open(); defer { stream.close() }
                var bytes = Data(), buffer = [UInt8](repeating: 0, count: 8192)
                while true {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count >= 0 else { throw URLError(.cannotDecodeRawData) }
                    if count == 0 { break }; bytes.append(contentsOf: buffer.prefix(count))
                }
                captured.httpBody = bytes
            }
            let (data, response) = try handler(captured)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

private final class ConversationSyncProbe: @unchecked Sendable {
    enum Behavior: Equatable { case normal, loseFirstResponse, rejectUnauthorized, rejectConflict, wrongOwner, wrongDevice }
    private let lock = NSLock()
    let account: String, device: String
    let behavior: Behavior
    private var received: [URLRequest] = []
    private var cache: [String: (Data, JSONValue)] = [:]
    private var texts: [String: String] = [:]
    private var ids: [String] = []
    init(account: String, device: String, behavior: Behavior) {
        self.account = account; self.device = device; self.behavior = behavior
    }
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return received }
    var cloud: ([String], [String: String]) { lock.lock(); defer { lock.unlock() }; return (ids, texts) }
    func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        received.append(request)
        let data = try #require(request.httpBody)
        let body = try #require(try JSONDecoder().decode(JSONValue.self, from: data).object)
        let key = try #require(request.value(forHTTPHeaderField: "Idempotency-Key"))
        let sequence = try #require(body["sync_sequence"]?.integer)
        let identifier = request.url!.pathComponents[3]
        func response(_ value: JSONValue, status: Int = 200) throws -> (Data, HTTPURLResponse) {
            (try JSONEncoder().encode(value), HTTPURLResponse(url: request.url!, statusCode: status,
                httpVersion: nil, headerFields: nil)!)
        }
        if behavior == .rejectUnauthorized { return try response(.object(["code": .string("device_invalid")]), status: 401) }
        if behavior == .rejectConflict { return try response(.object(["code": .string("idempotency_mismatch")]), status: 409) }
        if let cached = cache[key] {
            #expect(cached.0 == data)
            return try response(cached.1)
        }
        for item in body["messages"]?.array ?? [] {
            let message = try #require(item.object), id = try #require(message["id"]?.string)
            let text = try #require(message["text"]?.string)
            if texts[id] == nil { ids.append(id) }
            if request.httpMethod == "PUT" || message["operation"]?.string != "append" { texts[id] = text }
            else { texts[id, default: ""] += text }
        }
        let session = JSONValue.object(["id": .string(identifier), "sync_sequence": .integer(sequence),
            "owner_id": .string(behavior == .wrongOwner ? Identifiers.uuid7() : account),
            "device_id": .string(behavior == .wrongDevice ? Identifiers.uuid7() : device)])
        let acknowledgement: JSONValue = request.httpMethod == "PUT" ? session :
            .object(["accepted_sync_sequence": .integer(sequence), "session": session])
        cache[key] = (data, acknowledgement)
        if behavior == .loseFirstResponse && received.count == 1 { throw URLError(.networkConnectionLost) }
        return try response(acknowledgement)
    }
}

private final class ConversationSyncFixture {
    let root: URL, store: DurableStore, catalog: ConversationCatalog
    let credential: DeviceCredential, client: BackendClient, probe: ConversationSyncProbe
    let session: URLSession, host: String
    var namespace: String { "agent-turn-outbox:" + credential.accountID + ":" + credential.deviceID }
    var legacyNamespace: String { "agent-snapshot-outbox:" + credential.accountID + ":" + credential.deviceID }
    init(_ behavior: ConversationSyncProbe.Behavior = .normal) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("conversation-sync-" + Identifiers.uuid7())
        store = try DurableStore(url: root.appendingPathComponent("state.sqlite"))
        let credential = try DeviceCredential(accountID: Identifiers.uuid7(), deviceID: Identifiers.uuid7(),
            token: "synthetic-only", expiresAt: Date().addingTimeInterval(3600))
        self.credential = credential
        catalog = try ConversationCatalog(store: store, accountID: credential.accountID,
            deviceID: credential.deviceID, recoverInterrupted: false)
        let probe = ConversationSyncProbe(account: credential.accountID, device: credential.deviceID, behavior: behavior)
        self.probe = probe
        host = Identifiers.uuid7() + ".conversation-sync.invalid"
        ConversationSyncURLProtocol.register(host) { try probe.respond($0) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ConversationSyncURLProtocol.self]
        let session = URLSession(configuration: configuration); self.session = session
        client = try BackendClient(baseURL: URL(string: "https://" + host)!, transport: { request in
            let (data, response) = try await session.data(for: request)
            return (data, try #require(response as? HTTPURLResponse))
        }, credential: { credential })
    }
    deinit {
        session.invalidateAndCancel(); ConversationSyncURLProtocol.register(host, handler: nil)
        try? FileManager.default.removeItem(at: root)
    }
    func record(state: ConversationState = .running) throws -> LocalConversation {
        var value = LocalConversation(title: "Synthetic conversation", tool: "codex", workspace: root.path,
            options: LocalCLIOptions(tool: .codex))
        value.state = state; try catalog.save(value); return value
    }
    func save(_ messages: [ConversationSyncMessage], id: String) throws {
        try catalog.saveMessageData(JSONEncoder().encode(ConversationSyncDocument(messages: messages)), id: id)
    }
    func sync() -> ConversationSnapshotSync { .init(client: client, catalog: catalog, store: store) }
}

private func syncMessage(_ id: String, _ text: String, role: String = "assistant", date: Date = .init(timeIntervalSinceReferenceDate: 0)) -> ConversationSyncMessage {
    .init(id: id, role: role, text: text, createdAt: date)
}

private func requestBody(_ request: URLRequest) throws -> [String: JSONValue] {
    let bytes = try #require(request.httpBody)
    let value = try JSONDecoder().decode(JSONValue.self, from: bytes)
    return try #require(value.object)
}

@Suite struct ConversationSyncTests {
    @Test func openedCLIHistoryStaysLocalUntilExplicitlyEnabled() async throws {
        let fixture = try ConversationSyncFixture()
        var record = LocalConversation(title: "Selected CLI history", tool: "codex", workspace: fixture.root.path,
            options: LocalCLIOptions(tool: .codex), providerSessionID: UUID().uuidString)
        record.state = .stopped; record.nativeHistoryImport = true; record.cloudSyncEnabled = false
        let messages = ConversationSyncDocument(messages: [syncMessage("native-user", "Earlier CLI question", role: "user")])
        try fixture.catalog.save(record, messages: JSONEncoder().encode(messages))
        #expect(try fixture.store.all(LocalConversation.self, namespace: fixture.catalog.namespace).isEmpty)
        #expect(try fixture.store.get(Data.self, namespace: fixture.catalog.namespace + ":messages", key: record.id) == nil)
        #expect(try fixture.catalog.all().map(\.id) == [record.id])
        try await fixture.sync().synchronize()
        #expect(fixture.probe.requests.isEmpty)
        record.cloudSyncEnabled = true; try fixture.catalog.save(record)
        try await fixture.sync().synchronize()
        #expect(fixture.probe.requests.count == 1)
        #expect(fixture.probe.cloud.0 == ["native-user"])
        record.cloudSyncEnabled = false; try fixture.catalog.save(record)
        try fixture.save([syncMessage("native-user", "Earlier CLI question", role: "user"),
                          syncMessage("local-answer", "Keep subsequent work local")], id: record.id)
        try await fixture.sync().synchronize()
        #expect(fixture.probe.requests.count == 1)
    }
    @Test func unknownWriteRetriesExactBytesBeforeNewSuffixAndUnchangedTicksStayLocal() async throws {
        let fixture = try ConversationSyncFixture(.loseFirstResponse), record = try fixture.record()
        let initial = [syncMessage("user", "question", role: "user"), syncMessage("answer", "hello")]
        try fixture.save(initial, id: record.id)
        let savedRecord = try #require(try fixture.catalog.record(record.id))
        let candidate = try ConversationTurnPlanner.next(record: savedRecord,
            document: .init(messages: initial), state: .init(), stable: false)
        let planned = try #require(candidate)
        var queued = ConversationTurnCheckpoint()
        // Simulate a prior encoder's valid wire representation. The outbox must send
        // these exact retained bytes, not recreate JSON with today's encoder settings.
        queued.pending = .init(sequence: planned.sequence, key: planned.key, payload: planned.payload,
            encodedBody: Data(" \n".utf8) + planned.encodedBody, metadata: planned.metadata,
            updates: planned.updates, rejection: nil)
        try fixture.store.put(queued, namespace: fixture.namespace, key: record.id)
        let legacyBody: JSONValue = .object(["kept": .string("default JSON caller")])
        let defaultRequest = try fixture.client.makeRequest(method: "POST", path: ["materials"],
            body: legacyBody, idempotencyKey: Identifiers.uuid7())
        #expect(try JSONDecoder().decode(JSONValue.self, from: defaultRequest.httpBody!) == legacyBody)
        #expect(throws: (any Error).self) {
            try fixture.client.makeRequest(method: "POST", path: ["materials"], body: legacyBody,
                encodedBody: Data("{}".utf8), idempotencyKey: Identifiers.uuid7())
        }
        do { try await fixture.sync().synchronize(); Issue.record("Expected unknown outcome") }
        catch WorkbenchError.unknownOutcome { }
        let pending = try #require(try fixture.store.get(ConversationTurnCheckpoint.self,
            namespace: fixture.namespace, key: record.id)?.pending)
        // The message save does not update the catalog's timestamp; it must still sync.
        try fixture.save([syncMessage("user", "question", role: "user"),
            syncMessage("answer", "hello world", date: Date())], id: record.id)
        let restarted = fixture.sync()
        try await restarted.synchronize()
        var requests = fixture.probe.requests
        #expect(requests.count == 3)
        #expect(requests[0].httpBody == requests[1].httpBody && requests[1].httpBody == pending.encodedBody)
        #expect(requests[0].value(forHTTPHeaderField: "Idempotency-Key") == requests[1].value(forHTTPHeaderField: "Idempotency-Key"))
        let delta = try #require(try requestBody(requests[2])["messages"]?.array?.first?.object)
        #expect(delta["text"] == .string(" world") && delta["created_at"] == nil && delta["final"] == .bool(false))
        #expect(try requestBody(requests[2])["session"] == nil)
        try await restarted.synchronize(); #expect(fixture.probe.requests.count == 3)
        var stopped = try #require(try fixture.catalog.record(record.id)); stopped.state = .stopped
        try fixture.catalog.save(stopped); try await restarted.synchronize()
        requests = fixture.probe.requests
        #expect(try requestBody(requests.last!)["messages"]?.array?.allSatisfy { $0.object?["final"] == .bool(true) } == true)
        #expect(fixture.probe.cloud.1["answer"] == "hello world")
    }

    @Test func boundedBatchesCountEscapedBytesAndPreserveOneLargeMessageID() async throws {
        let fixture = try ConversationSyncFixture(), record = try fixture.record(state: .stopped)
        let escaped = String(repeating: "\u{1}", count: 400_000) // 2.4 MB in JSON, only 400 KB as raw UTF-8.
        let messages = (0..<205).map { syncMessage("m\($0)", "value \($0)") } + [syncMessage("large", escaped)]
        try fixture.save(messages, id: record.id); try await fixture.sync().synchronize()
        let requests = fixture.probe.requests
        #expect(requests.count == 5)
        for (index, request) in requests.enumerated() {
            let body = try requestBody(request)
            #expect(request.httpBody!.count < 2 * 1024 * 1024)
            #expect((body["messages"]?.array?.count ?? 0) <= 100)
            #expect(body["sync_sequence"]?.integer == Int64(index + 1))
        }
        #expect(fixture.probe.cloud.0 == messages.map(\.id))
        #expect(fixture.probe.cloud.1["large"] == escaped)
        try await fixture.sync().synchronize(); #expect(fixture.probe.requests.count == requests.count)
        let oversized = try fixture.record(state: .stopped)
        let oversizedMessages = [syncMessage("oversized", String(repeating: "x", count: 1_000_001))]
        try fixture.save(oversizedMessages, id: oversized.id)
        // Compare the retained wire bytes, not a second encoding whose object-key
        // order is unspecified. Rejection must leave the original file untouched.
        let originalBytes = try #require(try fixture.catalog.messageData(oversized.id))
        do { try await fixture.sync().synchronize(); Issue.record("Expected explicit message-size rejection") }
        catch WorkbenchError.invalid { }
        #expect(fixture.probe.requests.count == requests.count)
        #expect(try fixture.catalog.messageData(oversized.id) == originalBytes)
    }

    @Test func runningToolAndFollowingMessagesWaitInOrderUntilStable() async throws {
        let fixture = try ConversationSyncFixture(), record = try fixture.record()
        try fixture.save([syncMessage("user", "go", role: "user"), syncMessage("tool", "running", role: "tool"),
            syncMessage("answer", "result")], id: record.id)
        let sync = fixture.sync(); try await sync.synchronize()
        #expect(fixture.probe.cloud.0 == ["user"])
        try fixture.save([syncMessage("user", "go", role: "user"), syncMessage("tool", "completed", role: "tool"),
            syncMessage("answer", "result complete")], id: record.id)
        try await sync.synchronize(); #expect(fixture.probe.requests.count == 1)
        var stopped = try #require(try fixture.catalog.record(record.id)); stopped.state = .stopped
        try fixture.catalog.save(stopped); try await sync.synchronize()
        #expect(fixture.probe.cloud.0 == ["user", "tool", "answer"])
        #expect(fixture.probe.cloud.1["tool"] == "completed")
        let count = fixture.probe.requests.count
        // F04: Reassigning project_id after working must succeed and sync metadata.
        stopped.projectID = Identifiers.uuid7(); try fixture.catalog.save(stopped)
        try await sync.synchronize()
        #expect(fixture.probe.requests.count == count + 1)
        let reassignedBody = try requestBody(fixture.probe.requests.last!)
        #expect(reassignedBody["session"]?.object?["project_id"]?.string == stopped.projectID?.lowercased())
        #expect(try fixture.catalog.record(record.id)?.projectID == stopped.projectID)
        // Changing execution framework (agent) must remain forbidden.
        let beforeToolChange = fixture.probe.requests.count
        stopped.tool = "claude"; try fixture.catalog.save(stopped)
        do { try await sync.synchronize(); Issue.record("Expected immutable agent framework conflict") }
        catch WorkbenchError.conflict { }
        #expect(fixture.probe.requests.count == beforeToolChange)
    }

    @Test func pendingLegacySnapshotIsRetriedThenPromotedWithoutResendingHistory() async throws {
        let fixture = try ConversationSyncFixture(), record = try fixture.record()
        try fixture.save([syncMessage("old", "hello world")], id: record.id)
        var fields = try #require(ConversationTurnPlanner.metadata(record).object)
        fields["sync_sequence"] = .integer(7); fields["local_updated_at"] = .string("2026-11-30T12:00:00Z")
        fields["messages"] = .array([.object(["id": .string("old"), "role": .string("assistant"),
            "text": .string("hello"), "created_at": .string("2001-01-01T00:00:00Z")])])
        let legacy = ConversationLegacyCheckpoint(sequence: 7, key: Identifiers.uuid7(), payload: .object(fields),
            digest: "legacy-digest", delivered: false)
        try fixture.store.put(legacy, namespace: fixture.legacyNamespace, key: record.id)
        try await fixture.sync().synchronize()
        let requests = fixture.probe.requests
        #expect(requests.map(\.httpMethod) == ["PUT", "POST"])
        #expect(requests[0].value(forHTTPHeaderField: "Idempotency-Key") == legacy.key)
        #expect(try JSONDecoder().decode(JSONValue.self, from: requests[0].httpBody!) == legacy.payload)
        let promoted = try requestBody(requests[1])
        #expect(promoted["sync_sequence"] == .integer(8))
        #expect(promoted["messages"]?.array?.first?.object?["text"] == .string(" world"))
        #expect(promoted["session"] != nil && fixture.probe.cloud.1["old"] == "hello world")
        let preserved = try #require(try fixture.store.get(ConversationLegacyCheckpoint.self,
            namespace: fixture.legacyNamespace, key: record.id))
        #expect(preserved.delivered && preserved.payload == legacy.payload && preserved.key == legacy.key)
        try await fixture.sync().synchronize(); #expect(fixture.probe.requests.count == 2)
    }

    @Test func legacyConflictKeepsOriginalAndIdentityMismatchNeverAcknowledges() async throws {
        let legacyFixture = try ConversationSyncFixture(.rejectConflict), record = try legacyFixture.record()
        try legacyFixture.save([syncMessage("one", "local history")], id: record.id)
        let legacy = ConversationLegacyCheckpoint(sequence: 4, key: Identifiers.uuid7(),
            payload: .object(["sync_sequence": .integer(4), "messages": .array([])]), digest: "original", delivered: false)
        try legacyFixture.store.put(legacy, namespace: legacyFixture.legacyNamespace, key: record.id)
        for _ in 0..<2 {
            do { try await legacyFixture.sync().synchronize(); Issue.record("Expected preserved legacy conflict") }
            catch WorkbenchError.http(let status, _) { #expect(status == 409) }
        }
        #expect(legacyFixture.probe.requests.count == 1)
        #expect(try legacyFixture.store.get(ConversationLegacyCheckpoint.self,
            namespace: legacyFixture.legacyNamespace, key: record.id)?.delivered == false)
        #expect(try legacyFixture.store.get(ConversationTurnCheckpoint.self,
            namespace: legacyFixture.namespace, key: record.id) == nil)
        for behavior in [ConversationSyncProbe.Behavior.wrongOwner, .wrongDevice] {
            let fixture = try ConversationSyncFixture(behavior), row = try fixture.record()
            try fixture.save([syncMessage("one", "private")], id: row.id)
            for _ in 0..<2 {
                do { try await fixture.sync().synchronize(); Issue.record("Expected strict identity conflict") }
                catch WorkbenchError.conflict { }
            }
            let state = try #require(try fixture.store.get(ConversationTurnCheckpoint.self,
                namespace: fixture.namespace, key: row.id))
            #expect(state.sequence == 0 && state.pending?.rejection != nil && fixture.probe.requests.count == 1)
        }
    }

    @Test func unauthorizedResponseImmediatelyStopsThePass() async throws {
        let fixture = try ConversationSyncFixture(.rejectUnauthorized)
        for _ in 0..<2 {
            let record = try fixture.record(); try fixture.save([syncMessage("one", "local")], id: record.id)
        }
        do { try await fixture.sync().synchronize(); Issue.record("Expected credential invalidation") }
        catch WorkbenchError.http(let status, _) { #expect(status == 401) }
        #expect(fixture.probe.requests.count == 1)
        #expect(try fixture.catalog.all().count == 2)
    }
}
