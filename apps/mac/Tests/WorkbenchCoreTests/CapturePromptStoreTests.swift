import Foundation
import Testing
@testable import WorkbenchCore

struct CapturePromptStoreTests {
    @Test func promptClaimIsAtomicAcrossConnectionsAndSurvivesReopening() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("state.sqlite")
        let first = try DurableStore(url: url), second = try DurableStore(url: url)
        let catalog = try LocalMaterialCatalog(store: first, directory: root, scope: "local", cloudScope: false)
        let otherCatalog = try LocalMaterialCatalog(store: second, directory: root, scope: "local", cloudScope: false)
        let left = CapturePromptStore(catalog: catalog), right = CapturePromptStore(catalog: otherCatalog)
        let id = Identifiers.uuid7()
        try left.observe(id)
        let results = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask { try left.claim(id) }
            group.addTask { try right.claim(id) }
            var values: [Bool] = []
            for try await value in group { values.append(value) }
            return values
        }
        #expect(results.filter { $0 }.count == 1)
        let reopened = CapturePromptStore(catalog: try LocalMaterialCatalog(store: DurableStore(url: url), directory: root, scope: "local", cloudScope: false))
        try reopened.observe(id)
        #expect(try reopened.pending() == nil)
        #expect(try !reopened.claim(id))
        let privateCatalog = try LocalMaterialCatalog(store: first, directory: root, scope: "account:other", cloudScope: true)
        #expect(try CapturePromptStore(catalog: privateCatalog).pending() == nil)
    }
}
