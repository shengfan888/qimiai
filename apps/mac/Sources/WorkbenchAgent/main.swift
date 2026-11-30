import Foundation
import WorkbenchCore
import Darwin

@main struct WorkbenchAgentMain {
    @MainActor static func main() async {
        do { try await run() }
        catch {
            // URLSession errors can carry presigned URLs in NSError.userInfo.
            let diagnostic: String
            if case WorkbenchError.http(let status, let code) = error { diagnostic = "HTTP \(status) \(code)" }
            else { diagnostic = String(describing: type(of: error)) }
            FileHandle.standardError.write(Data("fde-agent: \(diagnostic)\n".utf8)); exit(1)
        }
    }
    @MainActor static func run() async throws {
        var arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--bundled"] {
            guard let group = Bundle.main.object(forInfoDictionaryKey: "FDEAppGroup") as? String,
                  let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { throw WorkbenchError.permission("Signed Agent App Group configuration unavailable") }
            arguments = ["--config", container.appendingPathComponent("Agent/config.json").path, "--run"]
        }
        guard arguments.count == 3, arguments[0] == "--config", ["--check-config", "--once", "--run", "--status"].contains(arguments[2]) else { throw WorkbenchError.invalid("Usage: fde-agent --config /absolute/config.json --check-config|--once|--run|--status") }
        guard arguments[1].hasPrefix("/") else { throw WorkbenchError.invalid("Absolute configuration path required") }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let configuration = try decoder.decode(AgentConfiguration.self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
        try configuration.validate()
        if arguments[2] == "--check-config" { print("Configuration valid; no credentials read, service registered or capture started."); return }
        let runtime: AgentRuntime
        if configuration.localCaptureOnly == true {
            runtime = try AgentRuntime(configuration: configuration)
        } else {
            guard let accountID = configuration.accountID, let deviceID = configuration.deviceID else { throw WorkbenchError.invalid("Cloud identity required") }
            let keychain = DeviceCredentialStore(service: configuration.credentialService, accessGroup: configuration.credentialAccessGroup)
            if let variable = configuration.developmentCredentialEnvironment {
                guard let token = ProcessInfo.processInfo.environment[variable], let expiry = configuration.developmentCredentialExpiresAt else { throw WorkbenchError.invalid("Explicit loopback credential environment and expiry required") }
                let credential = try DeviceCredential(accountID: accountID, deviceID: deviceID, token: token, expiresAt: expiry)
                runtime = try AgentRuntime(configuration: configuration, credential: credential, loadCredential: { credential }, clearCredential: {})
            } else if let credential = try keychain.load(accountID: accountID), credential.expiresAt > Date() {
                runtime = try AgentRuntime(configuration: configuration, credential: credential, loadCredential: {
                    guard let value = try keychain.load(accountID: accountID) else { throw WorkbenchError.permission("Credential removed") }; return value
                }, clearCredential: { try keychain.delete(accountID: accountID) })
            } else {
                // Missing/expired cloud enrollment cannot fabricate identity or block
                // an otherwise valid signed local recorder. Keychain errors still fail.
                runtime = try AgentRuntime(configuration: configuration.forLocalCapture())
            }
        }
        if arguments[2] == "--status" { print(String(decoding: try JSONEncoder().encode(await runtime.status()), as: UTF8.self)); return }
        if arguments[2] == "--once" { try await runtime.tick(); print(String(decoding: try JSONEncoder().encode(await runtime.status()), as: UTF8.self)); try await runtime.shutdown(); return }
        signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN)
        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        for source in [terminate, interrupt] { source.setEventHandler { Task { @MainActor in try? await runtime.shutdown() } }; source.resume() }
        try await runtime.start()
        while runtime.isRunning { try await Task.sleep(nanoseconds: 250_000_000) }
        terminate.cancel(); interrupt.cancel()
    }
}
