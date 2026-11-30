import Foundation
import Security
import ServiceManagement

/// No generic command, path read/write, JavaScript, shell, credential or terminal
/// methods. JSON payloads must also be validated against the native typed schema.
@objc public protocol WorkbenchAgentProtocol {
    func synchronizationStatus(withReply reply: @escaping (Data?, NSError?) -> Void)
    func recordingStatus(withReply reply: @escaping (Data?, NSError?) -> Void)
    func startRecording(_ validatedNativeRequest: Data, withReply reply: @escaping (Data?, NSError?) -> Void)
    func stopRecording(_ sessionID: String, withReply reply: @escaping (Data?, NSError?) -> Void)
    func pauseRecording(_ sessionID: String, withReply reply: @escaping (Data?, NSError?) -> Void)
    func markRecording(_ request: Data, withReply reply: @escaping (Data?, NSError?) -> Void)
    func exportRecording(_ request: Data, withReply reply: @escaping (Data?, NSError?) -> Void)
    func prepareForUpdate(withReply reply: @escaping (Data?, NSError?) -> Void)
    func desktopStatus(withReply reply: @escaping (Data?, NSError?) -> Void)
    func pairWorkspace(_ request: Data, withReply reply: @escaping (Data?, NSError?) -> Void)
    func restoreConflict(_ request: Data, withReply reply: @escaping (Data?, NSError?) -> Void)
    func synchronizeNow(withReply reply: @escaping (Data?, NSError?) -> Void)
    func captureSources(withReply reply: @escaping (Data?, NSError?) -> Void)
    func requestCapturePermission(_ request: Data, withReply reply: @escaping (Data?, NSError?) -> Void)
    func deactivateAccount(withReply reply: @escaping (Data?, NSError?) -> Void)
}

public struct SignedPeerPolicy: Sendable {
    public let teamID: String
    public let bundleID: String
    public init(teamID: String, bundleID: String) throws {
        guard teamID.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil,
              bundleID.range(of: "^[A-Za-z0-9]+(\\.[A-Za-z0-9-]+)+$", options: .regularExpression) != nil else { throw WorkbenchError.invalid("Signing identity") }
        self.teamID = teamID; self.bundleID = bundleID
    }
    public var requirement: String { "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\" and identifier \"\(bundleID)\"" }
    public func validateRequirement() throws {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(self.requirement as CFString, [], &requirement) == errSecSuccess else { throw WorkbenchError.invalid("Code signing requirement") }
    }
}

public final class SignedAgentListener: NSObject, NSXPCListenerDelegate {
    private let allowedMainApp: SignedPeerPolicy
    private let implementation: WorkbenchAgentProtocol
    private let listener: NSXPCListener
    public init(machServiceName: String, allowedMainApp: SignedPeerPolicy, implementation: WorkbenchAgentProtocol) throws {
        try allowedMainApp.validateRequirement()
        self.allowedMainApp = allowedMainApp; self.implementation = implementation
        listener = NSXPCListener(machServiceName: machServiceName)
        super.init()
        // OS validates the connection's audit identity, avoiding PID reuse races.
        listener.setConnectionCodeSigningRequirement(allowedMainApp.requirement)
        listener.delegate = self
    }
    public func resume() { listener.resume() }
    public func invalidate() { listener.invalidate() }
    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == getuid() else { return false }
        connection.setCodeSigningRequirement(allowedMainApp.requirement)
        connection.exportedInterface = NSXPCInterface(with: WorkbenchAgentProtocol.self)
        connection.exportedObject = implementation
        connection.resume(); return true
    }
}

public enum SignedAgentConnection {
    public static func connect(machServiceName: String, expectedAgent: SignedPeerPolicy) throws -> NSXPCConnection {
        try expectedAgent.validateRequirement()
        let connection = NSXPCConnection(machServiceName: machServiceName)
        // The main app validates the Agent, and the listener validates the main app.
        connection.setCodeSigningRequirement(expectedAgent.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: WorkbenchAgentProtocol.self)
        connection.resume(); return connection
    }
}

public enum AgentRegistration {
    public static func status(loginItemIdentifier: String) -> SMAppService.Status { SMAppService.loginItem(identifier: loginItemIdentifier).status }
    /// Only a native explicit enable action may call register; this library never
    /// installs, registers or changes system settings on construction/test.
    public static func registerAfterNativeEnable(loginItemIdentifier: String) throws { try SMAppService.loginItem(identifier: loginItemIdentifier).register() }
    public static func registerAgentAfterNativeEnable(plistName: String) throws { try SMAppService.agent(plistName: plistName).register() }
}
