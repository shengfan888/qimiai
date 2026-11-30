import Foundation
import Security
import WorkbenchCore

struct DesktopConfiguration: Codable {
    var webOrigin: URL
    var backendOrigin: URL
    var development: Bool
    var teamID: String?
    var mainBundleID: String
    var agentBundleID: String
    var appGroup: String?
    var machService: String?
    var keychainGroup: String?
    var credentialService: String
    var accountID: String?
    var deviceID: String?
    var tokenEnvironment: String?
    var tokenExpiresAt: Date?
    var developmentStateDirectory: URL?
    var allowedObjectHosts: Set<String>
    var webPolicy: DesktopOriginPolicy { get throws { try DesktopOriginPolicy(origin: webOrigin, development: development) } }
    var stateDirectory: URL {
        if development, let developmentStateDirectory { return developmentStateDirectory }
        if let appGroup, let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) { return container.appendingPathComponent("Desktop", isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FDEWorkbench/Development", isDirectory: true)
    }
    var agentStateDirectory: URL? {
        guard let appGroup, let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        return container.appendingPathComponent("Agent", isDirectory: true)
    }
    var signingBlock: String? {
        guard !development, let teamID, let appGroup, !appGroup.isEmpty, let machService, !machService.isEmpty,
              let keychainGroup, keychainGroup.hasPrefix(teamID + ".") else { return "当前是未签名开发版。请使用 Developer ID、App Group 与共享钥匙串配置打包，然后启用后台 Agent。" }
        do {
            let policy = try SignedPeerPolicy(teamID: teamID, bundleID: mainBundleID)
            var code: SecCode?; var requirement: SecRequirement?
            guard Bundle.main.bundleIdentifier == mainBundleID,
                  SecCodeCopySelf([], &code) == errSecSuccess,
                  SecRequirementCreateWithString(policy.requirement as CFString, [], &requirement) == errSecSuccess,
                  let code, let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return "应用签名与配置的 Team / Bundle ID 不符。请重新签名发布；不会连接未验证的 Agent。" }
            return nil
        } catch { return "签名配置无效。" }
    }
    static func load() throws -> Self {
        let info = Bundle.main.infoDictionary ?? [:]
        let development = info["FDEDevelopment"] as? Bool ?? true
        if development, let path = ProcessInfo.processInfo.environment["FDE_DESKTOP_CONFIG"] {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            let result = try decoder.decode(Self.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            guard result.development else { throw WorkbenchError.invalid("Development config cannot enable production signing") }
            try result.validate(); return result
        }
        let result = Self(webOrigin: URL(string: info["FDEWebOrigin"] as? String ?? "http://localhost:5173")!, backendOrigin: URL(string: info["FDEBackendOrigin"] as? String ?? "http://127.0.0.1:8000")!, development: development,
            teamID: info["FDETeamID"] as? String, mainBundleID: Bundle.main.bundleIdentifier ?? "ai.fde.workbench.development", agentBundleID: info["FDEAgentBundleID"] as? String ?? "ai.fde.workbench.development.agent",
            appGroup: info["FDEAppGroup"] as? String, machService: info["FDEMachService"] as? String, keychainGroup: info["FDEKeychainGroup"] as? String,
            credentialService: "ai.fde.workbench.device", accountID: UserDefaults.standard.string(forKey: "fde.accountID"), deviceID: nil, tokenEnvironment: nil, tokenExpiresAt: nil,
            allowedObjectHosts: Set(info["FDEObjectHosts"] as? [String] ?? []))
        try result.validate(); return result
    }
    func validate() throws {
        _ = try webPolicy; _ = try DesktopOriginPolicy(origin: backendOrigin, development: development)
        if tokenEnvironment != nil {
            guard development, ["localhost", "127.0.0.1", "::1"].contains(backendOrigin.host ?? ""), let developmentStateDirectory, developmentStateDirectory.isFileURL else { throw WorkbenchError.permission("Environment credentials require loopback development and an isolated temporary state directory") }
            let path = developmentStateDirectory.resolvingSymlinksInPath().path
            let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
            guard path.hasPrefix(temporary.hasSuffix("/") ? temporary : temporary + "/") || path.hasPrefix("/private/tmp/") else { throw WorkbenchError.permission("Synthetic credentials must use a dedicated temporary state directory") }
        }
    }
}

func safeFailure(_ error: Error) -> String {
    switch error {
    case WorkbenchError.invalid(let text), WorkbenchError.permission(let text), WorkbenchError.unavailable(let text), WorkbenchError.conflict(let text), WorkbenchError.unknownOutcome(let text): return text
    case WorkbenchError.http(let status, let code): return "服务暂未完成此操作（HTTP \(status) · \(code)）。"
    case WorkbenchError.io(let operation, let code): return "本地文件操作失败：\(operation)（\(code)）。"
    default: return "操作未完成（\(String(describing: type(of: error)))）。请检查连接与配置后重试。"
    }
}
