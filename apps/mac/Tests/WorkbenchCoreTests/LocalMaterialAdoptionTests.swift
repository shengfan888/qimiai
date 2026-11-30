import Foundation
import Testing
@testable import WorkbenchCore

@Suite struct LocalMaterialAdoptionTests {
    private func fixture() throws -> (URL, DurableStore, LocalMaterialCatalog) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fde-adoption-" + UUID().uuidString).resolvingSymlinksInPath()
        let store = try DurableStore(url: root.appendingPathComponent("state.sqlite"))
        return (root, store, try LocalMaterialCatalog(store: store, directory: root.appendingPathComponent("materials"), scope: "anonymous-installation", cloudScope: false))
    }
    private func note(_ catalog: LocalMaterialCatalog, _ title: String) throws -> LocalMaterial {
        try catalog.saveNote(id: nil, title: title, text: "original private bytes", revision: nil, projectID: nil, sourceURL: nil, sourceReference: nil)
    }
    @Test func anonymousItemsRemainVisibleAndEditableWithoutMakingThemAccountUploads() throws {
        let (root, store, anonymous) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try note(anonymous, "anonymous"), accountA = Identifiers.uuid7(), accountB = Identifiers.uuid7()
        let a = try LocalMaterialCatalog(store: store, directory: root.appendingPathComponent("materials"), scope: "account:" + accountA, cloudScope: true)
        let b = try LocalMaterialCatalog(store: store, directory: root.appendingPathComponent("materials"), scope: "account:" + accountB, cloudScope: true)
        let privateA = try note(a, "A only"), privateB = try note(b, "B only")
        let workspace = try LocalMaterialWorkspace(current: b, anonymous: anonymous, accountID: accountB)
        #expect(try workspace.catalog(for: source.id).namespace == anonymous.namespace)
        #expect(try workspace.catalog(for: privateB.id).namespace == b.namespace)
        #expect(throws: (any Error).self) { try workspace.catalog(for: privateA.id) }
        #expect(try workspace.adoption?.catalog.all().isEmpty == true)
        #expect(try anonymous.record(source.id).syncState == "local")
        let editing = try workspace.catalog(for: source.id)
        let edited = try editing.saveNote(id: source.id, title: "updated local original", text: "still only local", revision: source.revision, projectID: nil, sourceURL: nil, sourceReference: nil)
        #expect(edited.syncState == "local" && edited.revision == 2)
        #expect(try workspace.adoption?.catalog.all().isEmpty == true)
        #expect(try store.pendingCount(accountID: accountB) == 0)
        let offline = try LocalMaterialWorkspace(current: anonymous, anonymous: anonymous, accountID: nil)
        #expect(throws: (any Error).self) { try offline.assign(edited.id, projectID: Identifiers.uuid7(), revision: edited.revision) }
    }
    @Test func explicitAdoptionIsAccountStableIdempotentAndPreservesUnknownSyncAndOriginals() throws {
        let (root, store, anonymous) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try note(anonymous, "meeting"), accountA = Identifiers.uuid7(), accountB = Identifiers.uuid7(), project = Identifiers.uuid7()
        let originalURL = try anonymous.url(source), originalHash = try FileDurability.sha256(originalURL)
        let adoption = try LocalMaterialAdoption(source: anonymous, accountID: accountA)
        #expect(try adoption.catalog.all().isEmpty)
        let first = try adoption.adopt(source.id, revision: source.revision, projectID: project)
        #expect(first.id != source.id && first.projectID == project && first.syncState == "pending")
        #expect(first.adoptedFromID == source.id && first.adoptedFromRevision == source.revision)
        #expect(first.contentSHA256 == originalHash)
        #expect(try FileDurability.sha256(adoption.catalog.url(first)) == originalHash)
        #expect(try anonymous.record(source.id).revision == source.revision)
        #expect(try anonymous.record(source.id).projectID == nil)
        #expect(try anonymous.record(source.id).syncState == "local")
        #expect(try FileDurability.sha256(originalURL) == originalHash)
        var uncertain = first; uncertain.syncState = "error"; uncertain.cloudID = Identifiers.uuid7()
        try store.put(uncertain, namespace: adoption.catalog.namespace, key: first.id)
        let checkpoint = JSONValue.object(["fixed_request_key": .string("retain-this-key"), "outcome": .string("unknown")])
        try store.put(checkpoint, namespace: adoption.catalog.namespace + ":outbox", key: first.id)
        let reopened = try LocalMaterialAdoption(source: anonymous, accountID: accountA)
        let repeated = try reopened.adopt(source.id, revision: source.revision, projectID: project)
        #expect(repeated.id == first.id && repeated.syncState == "error" && repeated.cloudID == uncertain.cloudID)
        #expect(try store.get(JSONValue.self, namespace: adoption.catalog.namespace + ":outbox", key: first.id) == checkpoint)
        #expect(try reopened.catalog.all().count == 1)
        #expect(throws: (any Error).self) { try reopened.adopt(source.id, revision: source.revision, projectID: Identifiers.uuid7()) }
        let other = try LocalMaterialAdoption(source: anonymous, accountID: accountB)
        #expect(try other.catalog.all().isEmpty)
        #expect(throws: (any Error).self) { try other.catalog.record(first.id) }
        let second = try other.adopt(source.id, revision: source.revision, projectID: Identifiers.uuid7())
        #expect(second.id != first.id)
        #expect(try FileDurability.sha256(originalURL) == originalHash)
    }
    @Test func changedRevisionOrTamperedImportCannotBeAdoptedAsTheReviewedOriginal() throws {
        let (root, _, anonymous) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try note(anonymous, "source"), adoption = try LocalMaterialAdoption(source: anonymous, accountID: Identifiers.uuid7()), project = Identifiers.uuid7()
        let first = try adoption.adopt(source.id, revision: source.revision, projectID: project)
        let changed = try anonymous.saveNote(id: source.id, title: "new revision", text: "review again", revision: source.revision, projectID: nil, sourceURL: nil, sourceReference: nil)
        #expect(throws: (any Error).self) { try adoption.adopt(source.id, revision: source.revision, projectID: project) }
        let next = try adoption.adopt(source.id, revision: changed.revision, projectID: project)
        #expect(next.id != first.id && next.adoptedFromRevision == changed.revision)
        #expect(try anonymous.preview(source.id) == "review again")
        let external = root.appendingPathComponent("import.txt")
        try Data("original".utf8).write(to: external)
        let imported = try anonymous.importFile(external, mimeType: "text/plain", projectID: nil)
        let bytes = Data("tampered".utf8), local = try anonymous.url(imported)
        try bytes.write(to: local)
        #expect(throws: (any Error).self) { try adoption.adopt(imported.id, revision: imported.revision, projectID: project) }
        #expect(try Data(contentsOf: local) == bytes)
        #expect(try Data(contentsOf: external) == Data("original".utf8))
        #expect(try adoption.catalog.all().count == 2)
    }
}
