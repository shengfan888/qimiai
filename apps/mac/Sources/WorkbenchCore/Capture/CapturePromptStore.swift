import Foundation

/// The legacy keys are deliberately retained so an app upgrade cannot repeat a claimed prompt.
public final class CapturePromptStore: @unchecked Sendable {
    private let store: DurableStore
    private let namespace: String
    public init(catalog: LocalMaterialCatalog) {
        store = catalog.store; namespace = catalog.namespace + ":capture-prompts"
    }
    public func pending() throws -> String? { try store.get(String.self, namespace: namespace, key: "pending") }
    public func observe(_ captureID: String) throws {
        try store.transaction {
            guard try store.get(String.self, namespace: namespace, key: "observed") != captureID else { return }
            try store.put(captureID, namespace: namespace, key: "observed")
            if try store.get(Bool.self, namespace: namespace, key: "claimed:" + captureID) != true {
                try store.put(captureID, namespace: namespace, key: "pending")
            }
        }
    }
    public func claim(_ captureID: String) throws -> Bool {
        try store.transaction {
            guard try pending() == captureID,
                  try store.get(Bool.self, namespace: namespace, key: "claimed:" + captureID) != true else { return false }
            try store.put(true, namespace: namespace, key: "claimed:" + captureID)
            try store.removeDocument(namespace: namespace, key: "pending")
            return true
        }
    }
}

public struct CaptureMaterialOrigin: Codable, Sendable {
    public let recordingID: String
    public let accountID: String?
    public init(recordingID: String, accountID: String?) { self.recordingID = recordingID; self.accountID = accountID }
}

public final class CaptureOwnershipStore: @unchecked Sendable {
    private let store: DurableStore
    public init(store: DurableStore) { self.store = store }
    public func snapshot() throws -> [String: CaptureMaterialOrigin] {
        Dictionary(uniqueKeysWithValues: try store.all(CaptureMaterialOrigin.self, namespace: "capture-material-origins").map { ($0.recordingID, $0) })
    }
    public func remember(_ captureID: String, accountID: String?) throws -> CaptureMaterialOrigin {
        let value = CaptureMaterialOrigin(recordingID: captureID, accountID: accountID)
        try store.put(value, namespace: "capture-material-origins", key: captureID)
        return value
    }
}
