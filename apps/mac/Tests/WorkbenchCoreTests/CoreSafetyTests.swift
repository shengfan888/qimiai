import Foundation
import Testing
import WorkbenchAPI
@testable import WorkbenchCore

@Suite
final class CoreSafetyTests {
    private var directories: [URL] = []
    deinit { for url in directories { try? FileManager.default.removeItem(at: url) } }
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fde-tests-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileDurability.makePrivateDirectory(url)
        directories.append(url)
        return url
    }

    @Test func testDurableQueueRejectsDifferentContentAndRecoversUnknownWrite() throws {
        let url = try temporaryDirectory().appendingPathComponent("state.sqlite")
        let key = Identifiers.uuid7(); let account = Identifiers.uuid7(); let now = Date()
        var store: DurableStore? = try DurableStore(url: url)
        let id = try store!.enqueue(accountID: account, kind: "v42.start", payload: Data("A".utf8), key: key, replayPolicy: .requiresReconciliation, now: now)
        #expect((try store!.enqueue(accountID: account, kind: "v42.start", payload: Data("A".utf8), key: key, replayPolicy: .requiresReconciliation)) == (id))
        #expect(throws: (any Error).self) { try store!.enqueue(accountID: account, kind: "v42.start", payload: Data("B".utf8), key: key, replayPolicy: .requiresReconciliation) }
        #expect((try store!.lease(accountID: "another-account", now: now)) == nil)
        let lease = try #require(try store!.lease(accountID: account, now: now, duration: 1))
        store = nil
        store = try DurableStore(url: url)
        #expect((try store!.lease(accountID: account, now: now.addingTimeInterval(2))) == nil)
        #expect((try store!.item(id: id)?.state) == (.reconcile))
        #expect(throws: (any Error).self) { try store!.finish(id: id, token: lease.leaseToken!) }
    }

    @Test func testIdempotentQueueReclaimsExpiredLeaseWithNewToken() throws {
        let store = try DurableStore(url: temporaryDirectory().appendingPathComponent("state.sqlite"))
        let now = Date(); let account = Identifiers.uuid7()
        _ = try store.enqueue(accountID: account, kind: "upload", payload: Data("{}".utf8), key: Identifiers.uuid7(), replayPolicy: .idempotent, now: now)
        let first = try #require(try store.lease(accountID: account, now: now, duration: 1))
        let next = try #require(try store.lease(accountID: account, now: now.addingTimeInterval(2)))
        #expect((first.id) == (next.id)); #expect((first.leaseToken) != (next.leaseToken))
        #expect(throws: (any Error).self) { try store.finish(id: first.id, token: first.leaseToken!) }
        try store.finish(id: next.id, token: next.leaseToken!)
        #expect((try store.item(id: next.id)?.state) == (.complete))
    }

    @Test func testScanAndStagingExcludeSecretsGitAndSymlinkEscape() throws {
        let directory = try temporaryDirectory(); let root = directory.appendingPathComponent("root")
        try FileDurability.makePrivateDirectory(root)
        try Data("document".utf8).write(to: root.appendingPathComponent("note.md"))
        try Data("secret".utf8).write(to: root.appendingPathComponent(".env.txt"))
        let git = root.appendingPathComponent("repo/.git"); try FileDurability.makePrivateDirectory(git)
        try Data("git".utf8).write(to: git.appendingPathComponent("config"))
        let external = directory.appendingPathComponent("outside.md"); try Data("private".utf8).write(to: external)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape.md"), withDestinationURL: external)
        let entries = try FileScanner.scan(root: root, policy: ScanPolicy())
        #expect((entries.first(where: { $0.path == ".env.txt" })?.exclusion) == (.secret))
        #expect((entries.first(where: { $0.path == "repo" })?.exclusion) == (.git))
        #expect((entries.first(where: { $0.path == "escape.md" })?.exclusion) == (.symlink))
        #expect(!(entries.contains(where: { $0.path.contains(".git/config") })))
        let staged = try StableStaging.stage(root: root, relativePath: "note.md", stagingDirectory: directory.appendingPathComponent("staging"))
        #expect((staged.sha256) == (try FileDurability.sha256(root.appendingPathComponent("note.md"))))
        #expect((try Data(contentsOf: staged.url)) == (Data("document".utf8)))
        #expect(throws: (any Error).self) { try StableStaging.stage(root: root, relativePath: "escape.md", stagingDirectory: directory.appendingPathComponent("staging")) }
        #expect(throws: (any Error).self) { try StableStaging.stage(root: root, relativePath: "../outside.md", stagingDirectory: directory.appendingPathComponent("staging")) }
        #expect(throws: (any Error).self) { try FileScanner.scan(root: directory.appendingPathComponent("missing"), policy: ScanPolicy()) }
    }

    @Test func testDownloadPreservesOriginalInodeForExistingWriter() throws {
        let root = try temporaryDirectory()
        let local = root.appendingPathComponent("report.txt"); let incoming = root.appendingPathComponent("incoming.txt")
        try Data("original".utf8).write(to: local); try Data("remote".utf8).write(to: incoming)
        let writer = try FileHandle(forWritingTo: local); defer { try? writer.close() }
        let result = try ProtectedDownloads.install(incoming: incoming, destination: local, expectedSHA256: FileDurability.sha256(incoming), baselineSHA256: FileDurability.sha256(local), preservedDirectory: root.appendingPathComponent("preserved"))
        #expect(result.installed)
        try writer.seek(toOffset: 0); try writer.write(contentsOf: Data("lateSAVE".utf8)); try writer.synchronize()
        #expect((try String(contentsOf: local, encoding: .utf8)) == ("remote"))
        #expect((try String(contentsOf: #require(result.preservedOriginal), encoding: .utf8)) == ("lateSAVE"))
    }

    @Test func testExpiredBaselineAndCloudConfirmationBlockUnsafeDeletion() throws {
        var baseline = SyncBaseline(cursor: "1", expiresAt: Date().addingTimeInterval(-1), hashes: ["note.md": "abc"])
        #expect(throws: (any Error).self) { try baseline.requireFresh() }; #expect(!(baseline.mayUpload("note.md"))); #expect((baseline.state) == (.rebuildRequired))
        let root = try temporaryDirectory(); let store = try DurableStore(url: root.appendingPathComponent("state.sqlite"))
        let journal = try RecordingJournal(store: store, directory: root.appendingPathComponent("recordings"))
        let manifest = try journal.prepare(ownerID: Identifiers.uuid7(), sources: [.screen: "display:1"])
        let segment = try journal.begin(sessionID: manifest.id, trackID: manifest.tracks[0].id, at: 1, codec: "h264")
        try Data("sealed test segment".utf8).write(to: segment.localURL)
        try journal.seal(segment, end: 100)
        #expect(throws: (any Error).self) { try journal.removeConfirmedLocalCopy(sessionID: manifest.id, segmentID: segment.id) }
        #expect(FileManager.default.fileExists(atPath: segment.localURL.path))
        let saved = try #require(try journal.manifest(manifest.id).segments.first)
        #expect(throws: (any Error).self) { try journal.confirmCloud(sessionID: manifest.id, segmentID: segment.id, versionID: Identifiers.uuid7(), sha256: "wrong", size: saved.size!) }
        try journal.confirmCloud(sessionID: manifest.id, segmentID: segment.id, versionID: Identifiers.uuid7(), sha256: saved.sha256!, size: saved.size!)
        try journal.removeConfirmedLocalCopy(sessionID: manifest.id, segmentID: segment.id)
        #expect(!(FileManager.default.fileExists(atPath: segment.localURL.path)))
    }

    @Test func testCommandAndIntentBoundariesRejectInjection() throws {
        #expect(throws: (any Error).self) { try V42Template.identifier("--team evil") }
        #expect(throws: (any Error).self) { try V42Template.identifier("computer; rm -rf /") }
        #expect(throws: (any Error).self) { try V42Template.terminal("%1; echo x") }
        #expect(throws: (any Error).self) { try V42Template.arguments(.workspaceCreate) }
        let id = Identifiers.uuid7()
        #expect((try ExecutionIntent.deepLink(URL(string: "fdewb://execution/\(id)/start")!).runID) == (id))
        #expect(throws: (any Error).self) { try ExecutionIntent.deepLink(URL(string: "fdewb://execution/\(id)/start?command=sh")!) }
        #expect(throws: (any Error).self) { try ExecutionIntent.webMessage(runID: id, action: .start, sourceOrigin: URL(string: "https://attacker.test")!, allowedOrigin: URL(string: "https://work.test")!, isTopFrame: true) }
        #expect(throws: (any Error).self) { try ExecutionIntent.webMessage(runID: id, action: .start, sourceOrigin: URL(string: "https://work.test")!, allowedOrigin: URL(string: "https://work.test")!, isTopFrame: false) }
        let policy = try V42ReleasePolicy(version: "validated-only", sha256: String(repeating: "a", count: 64), allowedCapabilities: ["agent.start": .write])
        let snapshot = V42CapabilitySnapshot(version: "unknown", binarySHA256: policy.sha256, capabilities: ["agent.start": .write], observedAt: Date())
        #expect(!(snapshot.admits(.agentStart, policy: policy)))
        #expect(V42Template.workbenchState("blocked") == "waiting_for_person")
        #expect(V42Template.workbenchState("done") == "round_complete")
        let observation = try ExecutionObservation(state: "round_complete", terminalID: nil)
        let observationJSON = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(observation))
        #expect(observationJSON.object?["observed_at"] == nil)
        #expect(throws: (any Error).self) { try V42ReleasePolicy(version: "x", sha256: policy.sha256, allowedCapabilities: ["term.close": .destructive]) }
    }

    @Test func testHTTPWriteHeadersAndOriginAreConstrained() throws {
        let credential = try DeviceCredential(accountID: Identifiers.uuid7(), deviceID: Identifiers.uuid7(), token: "test-not-a-secret", expiresAt: Date().addingTimeInterval(60))
        let client = try BackendClient(baseURL: URL(string: "https://work.example")!) { credential }
        #expect(throws: (any Error).self) { try client.makeRequest(method: "POST", path: ["uploads"]) }
        #expect(throws: (any Error).self) { try client.makeRequest(method: "PATCH", path: ["assets", Identifiers.uuid7()], idempotencyKey: Identifiers.uuid7()) }
        #expect(throws: (any Error).self) { try client.makeRequest(method: "GET", path: ["..", "token"]) }
        let key = Identifiers.uuid7()
        let request = try client.makeRequest(method: "PATCH", path: ["assets", Identifiers.uuid7()], idempotencyKey: key, ifMatch: "2")
        #expect((request.value(forHTTPHeaderField: "Idempotency-Key")) == (key))
        #expect((request.value(forHTTPHeaderField: "If-Match")) == ("2"))
        #expect(request.url!.path.hasPrefix("/v1/assets/"))
        #expect(throws: (any Error).self) { try BackendClient(baseURL: URL(string: "http://public.example")!) { credential } }
    }

    @Test func testRealPTYByteStreamAndExactNanoseconds() async throws {
        let terminal = try TerminalSession(executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["PTY-byte-test"])
        defer { terminal.detach() }
        var bytes = Data()
        for try await chunk in terminal.bytes { bytes.append(chunk) }
        #expect(String(decoding: bytes, as: UTF8.self) == "PTY-byte-test")
        let timestamp: Int64 = 9_123_456_789_123_456_789
        let encoded = try JSONEncoder().encode(JSONValue.integer(timestamp))
        #expect(try JSONDecoder().decode(JSONValue.self, from: encoded).integer == timestamp)
    }

    @Test func testGeneratedContractPreservesNullableVersionAndIdentityFields() throws {
        let id = Identifiers.uuid7()
        var upload = Components.Schemas.UploadCreate(filename: "note.md", size: 9)
        upload.project_id = id; upload.asset_id = id; upload.base_version_id = id; upload.path = "note.md"
        let bytes = try JSONEncoder().encode(upload)
        let json = try JSONDecoder().decode(JSONValue.self, from: bytes)
        #expect(json.object?["project_id"]?.string == id)
        #expect(json.object?["asset_id"]?.string == id)
        #expect(json.object?["base_version_id"]?.string == id)
        #expect(json.object?["path"]?.string == "note.md")
        var observation = Components.Schemas.ObservationInput(state: .working)
        observation.terminal_id = "0123456789abcdef0123456789abcdefp1"
        #expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(observation)).object?["terminal_id"]?.string == observation.terminal_id)
        var commit = Components.Schemas.VersionCommit()
        commit.base_version_id = id; commit.sync_root_id = id; commit.baseline_token = "baseline"; commit.sync_cursor = 17
        #expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(commit)).object?["sync_cursor"]?.integer == 17)
        let nullable = Data("{\"filename\":\"note.md\",\"size\":9,\"project_id\":null}".utf8)
        #expect(try JSONDecoder().decode(Components.Schemas.UploadCreate.self, from: nullable).project_id == nil)
    }

    @Test func testWatchFailureStillReconcilesButCancellationStops() async {
        var reconciliations = 0
        var observations: [String] = []
        let continued = await V42WatchCycle.run(watch: {
            throw WorkbenchError.unknownOutcome("watch timed out")
        }, reconcile: {
            reconciliations += 1; observations.append("working")
        }, failed: { observations.append("unknown") })
        #expect(continued)
        #expect(reconciliations == 1)
        #expect(observations == ["unknown", "working"])
        let cancelled = await V42WatchCycle.run(watch: {
            throw CancellationError()
        }, reconcile: { reconciliations += 1 }, failed: { observations.append("unknown") })
        #expect(!cancelled)
        #expect(reconciliations == 1)
        #expect(observations == ["unknown", "working"])
    }

    @Test(.timeLimit(.minutes(1))) func testControlledProcessCancellationEndsLocalWatchProcess() async throws {
        let task = Task { try await ControlledProcess.run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], timeout: 40) }
        defer { task.cancel() }
        try await Task.sleep(nanoseconds: 50_000_000)
        let cancelledAt = Date(); task.cancel()
        do { _ = try await task.value; Issue.record("Cancelled process returned success") }
        catch { #expect(error is CancellationError) }
        #expect(Date().timeIntervalSince(cancelledAt) < 2)
    }
}
