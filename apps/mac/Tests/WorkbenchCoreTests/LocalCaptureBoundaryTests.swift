import Foundation
import Testing
@testable import WorkbenchCore

private final class CaptureRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

@Suite struct LocalCaptureBoundaryTests {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fde-local-capture-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileDurability.makePrivateDirectory(root); return root
    }
    private func journal(_ root: URL) throws -> RecordingJournal {
        try RecordingJournal(store: DurableStore(url: root.appendingPathComponent("state.sqlite")), directory: root.appendingPathComponent("recordings"))
    }
    private func sealed(_ journal: RecordingJournal, owner: String) throws -> RecordingManifest {
        let manifest = try journal.prepare(ownerID: owner, sources: [.microphone: "fixture-source"])
        try journal.setState(manifest.id, state: .recording)
        let segment = try journal.begin(sessionID: manifest.id, trackID: manifest.tracks[0].id, at: manifest.hostAnchorNanoseconds, codec: "aac")
        try FileDurability.writeAtomically(Data("synthetic sealed bytes; no media capture".utf8), to: segment.localURL)
        try journal.seal(segment, end: manifest.hostAnchorNanoseconds + 1_000_000_000)
        try journal.setState(manifest.id, state: .stopped)
        return try journal.manifest(manifest.id)
    }
    private func cloudConfiguration(_ root: URL, credential: DeviceCredential) -> AgentConfiguration {
        AgentConfiguration(backendURL: URL(string: "http://127.0.0.1")!, accountID: credential.accountID, deviceID: credential.deviceID, stateDirectory: root, credentialService: "test-only", agentBundleID: "invalid.fixture.capture.agent", requireSignedIPC: false, allowLoopbackHTTP: true, developmentCredentialEnvironment: "FDE_TEST_CAPTURE_TOKEN", developmentCredentialExpiresAt: credential.expiresAt, allowedObjectHosts: ["127.0.0.1"], pollSeconds: 5, pairings: [])
    }
    @Test func localScopePersistsAndSealingNeverQueuesCloudWork() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let local = try journal(root), owner = try RecordingJournal.localOwnerID(store: local.store)
        #expect(RecordingJournal.isLocalOwner(owner))
        let manifest = try sealed(local, owner: owner)
        try local.enqueueSealed(ownerID: owner)
        #expect(try local.store.pendingCount(accountID: owner) == 0)
        #expect(try local.manifest(manifest.id).segments[0].state == .sealed)
        let reopened = try journal(root)
        #expect(try RecordingJournal.localOwnerID(store: reopened.store) == owner)
        let cloudOwner = Identifiers.uuid7()
        _ = try sealed(local, owner: cloudOwner)
        #expect(try local.store.pendingCount(accountID: cloudOwner) == 1)
        #expect(try reopened.manifest(manifest.id).ownerID == owner)
    }
    @Test @MainActor func localConfigurationStillRequiresRealSigningWithoutIdentity() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let credential = try DeviceCredential(accountID: Identifiers.uuid7(), deviceID: Identifiers.uuid7(), token: "fixture", expiresAt: Date().addingTimeInterval(300))
        var config = cloudConfiguration(root, credential: credential)
        config.requireSignedIPC = true; config.allowLoopbackHTTP = false; config.backendURL = URL(string: "https://backend.invalid")!
        config.teamID = "ABCDEFGHIJ"; config.mainBundleID = "invalid.fixture.desktop"
        config.machServiceName = "invalid.fixture.capture.service"; config.appGroupIdentifier = "group.invalid.fixture.capture"
        config.credentialAccessGroup = "ABCDEFGHIJ.fde-workbench"
        let local = try config.forLocalCapture()
        #expect(local.accountID == nil && local.deviceID == nil && local.developmentCredentialEnvironment == nil)
        try local.validate()
        // The test runner is not the signed Agent: this must fail before state creation.
        #expect(throws: (any Error).self) { try AgentRuntime(configuration: local) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("state.sqlite").path))
        var unsigned = local; unsigned.requireSignedIPC = false
        #expect(throws: (any Error).self) { try unsigned.validate() }
        var injected = local; injected.accountID = credential.accountID
        #expect(throws: (any Error).self) { try injected.validate() }
    }
    @Test @MainActor func captureSignatureGateMakesNoCloudRequestAndEnrollmentNeverAdoptsLocalHistory() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let prior = try journal(root), owner = try RecordingJournal.localOwnerID(store: prior.store)
        let localRecording = try sealed(prior, owner: owner)
        let otherRecording = try sealed(prior, owner: Identifiers.uuid7())
        let credential = try DeviceCredential(accountID: Identifiers.uuid7(), deviceID: Identifiers.uuid7(), token: "fixture", expiresAt: Date().addingTimeInterval(300))
        let counter = CaptureRequestCounter()
        let runtime = try AgentRuntime(configuration: cloudConfiguration(root, credential: credential), credential: credential, loadCredential: { credential }, clearCredential: {}, transport: { _ in counter.increment(); throw WorkbenchError.unavailable("offline fixture") })
        let snapshot = try await runtime.desktopSnapshot()
        #expect(snapshot.recordings.contains { $0.id == localRecording.id && $0.localOnly })
        #expect(!snapshot.recordings.contains { $0.id == otherRecording.id })
        #expect(runtime.localOwnerID == owner)
        #expect(try runtime.store.pendingCount(accountID: credential.accountID) == 0)
        #expect(try runtime.journal.manifest(localRecording.id).ownerID == owner)
        #expect(Bundle.main.bundleIdentifier != "invalid.fixture.capture.agent")
        // Stops at the production signing gate before reading TCC or starting a source.
        do {
            _ = try await runtime.startRecording(NativeRecordingRequest(displayID: nil, windowID: nil, systemAudio: false, microphoneDeviceID: "fixture-source", cameraDeviceID: nil, confirmedAt: Date()))
            Issue.record("Unsigned test runner reached capture")
        } catch WorkbenchError.permission(let reason) {
            #expect(reason == "Recording requires the signed Agent configuration")
        }
        #expect(counter.count == 0)
        try await runtime.shutdown()
    }
    @Test func markersPersistAndLegacyManifestsDecode() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let local = try journal(root), owner = try RecordingJournal.localOwnerID(store: local.store)
        let manifest = try local.prepare(ownerID: owner, sources: [.microphone: "fixture"])
        #expect(throws: (any Error).self) { try local.mark(sessionID: manifest.id, text: "too early") }
        try local.setState(manifest.id, state: .recording)
        let marker = try local.mark(sessionID: manifest.id, text: "决策点")
        #expect(marker.atNanoseconds >= manifest.hostAnchorNanoseconds)
        #expect(try local.manifest(manifest.id).markers?.first?.text == "决策点")
        #expect(throws: (any Error).self) { try local.mark(sessionID: manifest.id, text: String(repeating: "x", count: 2049)) }
        var value = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any])
        value.removeValue(forKey: "markers")
        #expect(try JSONDecoder().decode(RecordingManifest.self, from: JSONSerialization.data(withJSONObject: value)).markers == nil)
    }
    @Test func explicitExportCopiesVerifiedPortableFilesWithoutAdoptionOrDeletion() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let local = try journal(root), owner = try RecordingJournal.localOwnerID(store: local.store)
        let manifest = try sealed(local, owner: owner), segment = manifest.segments[0]
        let selected = root.appendingPathComponent("exports"); try FileDurability.makePrivateDirectory(selected)
        let export = try local.exportCopy(sessionID: manifest.id, ownerID: owner, to: selected)
        #expect(export.fileCount == 1)
        #expect(export.directory.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
                == selected.standardizedFileURL.resolvingSymlinksInPath().path)
        let bytes = try Data(contentsOf: export.directory.appendingPathComponent("manifest.json"))
        #expect(!String(decoding: bytes, as: UTF8.self).contains(root.path))
        let metadata = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let segments = try #require(metadata["segments"] as? [[String: Any]])
        let filename = try #require(segments.first?["fileName"] as? String)
        #expect(!filename.contains("/"))
        #expect(try FileDurability.sha256(export.directory.appendingPathComponent(filename)) == segment.sha256)
        #expect(FileManager.default.fileExists(atPath: segment.localURL.path))
        #expect(try local.manifest(manifest.id).ownerID == owner)
        #expect(try local.manifest(manifest.id).segments[0].state == .sealed)
        #expect(try local.store.pendingCount(accountID: owner) == 0)
        #expect(throws: (any Error).self) { try local.exportCopy(sessionID: manifest.id, ownerID: Identifiers.uuid7(), to: selected) }
        #expect(throws: (any Error).self) { try local.exportCopy(sessionID: manifest.id, ownerID: owner, to: local.directory) }
    }
    @Test func exportRejectsCorruptOrLinkedSourcesAndActiveCapture() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let local = try journal(root), owner = try RecordingJournal.localOwnerID(store: local.store)
        let manifest = try sealed(local, owner: owner), segment = manifest.segments[0]
        let selected = root.appendingPathComponent("exports"); try FileDurability.makePrivateDirectory(selected)
        try local.setState(manifest.id, state: .recording)
        #expect(throws: (any Error).self) { try local.exportCopy(sessionID: manifest.id, ownerID: owner, to: selected) }
        try local.setState(manifest.id, state: .stopped)
        try Data("changed".utf8).write(to: segment.localURL)
        #expect(throws: (any Error).self) { try local.exportCopy(sessionID: manifest.id, ownerID: owner, to: selected) }
        let external = root.appendingPathComponent("external.mov"); try FileManager.default.moveItem(at: segment.localURL, to: external)
        try FileManager.default.createSymbolicLink(at: segment.localURL, withDestinationURL: external)
        #expect(throws: (any Error).self) { try local.exportCopy(sessionID: manifest.id, ownerID: owner, to: selected) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: selected.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: external.path))
    }
}
