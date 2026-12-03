import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ServiceManagement
import UserNotifications
import WorkbenchCore

struct IntentReview: Identifiable { let id = UUID(); let execution: ValidatedExecution }
struct BriefReview: Identifiable { let id = UUID(); let sendKey = Identifiers.uuid7(); let brief: ReviewedExecutionBrief; let coordinator: ExecutionCoordinator; let canSend: Bool }
struct V42DesktopTrust: Decodable { let policy: V42ReleasePolicy; let linkedV42UserID: String; let verifiedTargetFeatures: [String: Set<String>] }
struct ProjectChoice: Identifiable { let id: String; let name: String }
private struct CaptureMaterialOrigin: Codable { let recordingID: String; let accountID: String? }
struct ResourceReview: Identifiable { let id = UUID(); let title: String; let text: String }
enum DesktopPage: String, CaseIterable, Identifiable {
    case workbench = "工作台", management = "管理中心", terminal = "终端", sync = "文件同步", recording = "录制", settings = "设置"
    var id: String { rawValue }
    var icon: String { switch self { case .workbench: return "square.grid.2x2"; case .management: return "lock.shield"; case .terminal: return "terminal"; case .sync: return "arrow.triangle.2.circlepath"; case .recording: return "record.circle"; case .settings: return "gearshape" } }
}

@MainActor final class DesktopModel: ObservableObject {
    @Published var page: DesktopPage = .workbench
    @Published var terminals: [TerminalPane] = []
    @Published var selectedTerminal: UUID?
    @Published var busy = false
    @Published var error: String?
    @Published var notice: String?
    @Published var deviceLabel = "设备未连接"
    @Published var agentSnapshot: NativeAgentSnapshot?
    @Published var captureSnapshot: NativeAgentSnapshot?
    @Published var captureFailure: String?
    private var foregroundCapture: ForegroundCaptureHost?
    private var captureOrigins: [String: CaptureMaterialOrigin] = [:]
    private var backgroundRecordingAccountID: String?
    var allRecordings: [NativeRecordingSummary] {
        let foreground = (captureSnapshot?.recordings ?? []).filter { recording in
            guard let owner = captureOrigins[recording.id]?.accountID else { return true }
            return owner == account?.accountID
        }
        let background = (agentSnapshot?.recordings ?? []).filter { $0.localOnly || (account != nil && backgroundRecordingAccountID == account?.accountID) }
        return (foreground + background).sorted { $0.startedAt > $1.startedAt }
    }
    @Published var captureSources: NativeCaptureSources?
    @Published var agentFailure: String?
    @Published var intentReview: IntentReview?
    @Published var briefReview: BriefReview?
    @Published var resourceReview: ResourceReview?
    @Published var credentialPresent = false
    @Published var nativeLoginInProgress = false
    private let nativeLoginSession = NativeLoginSession()
    @Published var v42Status = "尚未配置受信任的版本、哈希与目标能力矩阵。"
    @Published var v42Ready = false
    @Published var v42AllowedReports: Set<V42ReadOnlyReport> = []
    @Published var notificationStatus = "未请求系统通知权限"
    @Published var projects: [ProjectChoice] = []
    @Published var conversationHistory: [LocalConversation] = []
    @Published var captureMode = "screen"
    @Published var hiddenTerminals: Set<UUID> = []
    @Published var cliStatuses: [CLIInstallStatus] = []
    let cliInstaller = CLIInstaller()
    var autoInstallMissingCLIs: Bool {
        get { UserDefaults.standard.object(forKey: "fde.cli.autoInstallMissing") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "fde.cli.autoInstallMissing")
            objectWillChange.send()
            if newValue { Task { await self.cliInstaller.ensureAllMissingInBackground(); await self.refreshCLIStatuses() } }
        }
    }
    private var conversationCatalog: ConversationCatalog?
    private var agentWindows: [AgentWindow] = []
    var bringWorkbenchToFront: (() -> Void)?
    private var connectionClosing = false
    private lazy var chatAdapter = DesktopChatAdapter(catalog: { [weak self] in
        guard let self, !self.connectionClosing else { throw WorkbenchError.unavailable("正在切换工作区") }
        return try self.currentCatalog()
    }, changed: { [weak self] in self?.reloadConversations() }, backend: { [weak self] in self?.client }, installer: cliInstaller)
    let configuration: DesktopConfiguration
    let workbench: LocalWorkbenchSurface
    let management: WorkbenchWebSurface
    private var materialCatalog: LocalMaterialCatalog?
    private var materialWorkspace: LocalMaterialWorkspace?
    private var adoptedMaterialSync: LocalMaterialSync?
    private var snapshotSync: ConversationSnapshotSync?
    private var materialSync: LocalMaterialSync?
    private var assetUploads: LocalAssetUploadQueue?
    private var capturedMaterials: CapturedMaterialSync?
    private var cloudSyncTask: Task<Void, Never>?
    private var cloudSyncID: UUID?
    private var lastCloudSyncAt: Date?
    private lazy var workbenchAdapter = DesktopWorkbenchAdapter(catalog: { [weak self] in
        guard let self, !self.connectionClosing else { throw WorkbenchError.unavailable("正在切换工作区") }
        return try self.currentMaterials()
    }, client: { [weak self] in self?.client }, uploads: { [weak self] in
        guard let self else { throw WorkbenchError.unavailable("工作区已关闭") }; return try self.currentAssetUploads()
    })
    private(set) var client: BackendClient?
    private var credential: DeviceCredential?
    private var account: AccountSession?
    private var verifiedActor: JSONValue?
    private var store: DurableStore?
    private var agent: NativeAgentClient?
    private var provider: Vibe42Provider?
    private var coordinators: [String: ExecutionCoordinator] = [:]
    private var poller: Task<Void, Never>?
    private var notificationKeys: Set<String> = []
    var agentBlock: String? { configuration.signingBlock ?? agentFailure ?? (agent == nil ? "请在设置中启用本机采集服务；本地录制无需云端账号。" : nil) }
    var terminal: TerminalPane? { terminals.first { $0.id == selectedTerminal } }
    init() {
        var startupFailure: String?
        do { configuration = try DesktopConfiguration.load() }
        catch {
            startupFailure = safeFailure(error)
            configuration = DesktopConfiguration(webOrigin: URL(string: "http://localhost:5173")!, backendOrigin: URL(string: "http://127.0.0.1:8000")!, development: true, mainBundleID: "ai.fde.workbench.development", agentBundleID: "ai.fde.workbench.development.agent", credentialService: "ai.fde.workbench.device", allowedObjectHosts: [])
        }
        workbench = LocalWorkbenchSurface(nativeCaptureBar: true)
        management = WorkbenchWebSurface(policy: try! configuration.webPolicy)
        error = startupFailure
        workbench.onIntent = { [weak self] intent in self?.receive(intent) }
        workbench.onAgentRequest = { [weak self] request in
            guard let self, !self.connectionClosing else { throw WorkbenchError.unavailable("正在切换工作区") }
            if request.op == "newWindow" { try self.openAgentWindow(); return .object(["opened": .bool(true)]) }
            return try await self.chatAdapter.handle(request)
        }
        workbench.onWorkbenchRequest = { [weak self] request in
            guard let self else { throw WorkbenchError.unavailable("工作台已关闭") }
            return try await self.handleWorkbench(request)
        }
        do {
            if let variable = configuration.tokenEnvironment, let token = ProcessInfo.processInfo.environment[variable], let accountID = configuration.accountID, let deviceID = configuration.deviceID, let expiry = configuration.tokenExpiresAt {
                try connect(try DeviceCredential(accountID: accountID, deviceID: deviceID, token: token, expiresAt: expiry), enrolled: false)
            } else if let accountID = configuration.accountID {
                if let saved = try keychain.load(accountID: accountID) { try connect(saved, enrolled: false) }
                else if configuration.signingBlock == nil {
                    // Only the verified signed app may restore its legacy shared item.
                    let shared = DeviceCredentialStore(service: configuration.credentialService, accessGroup: configuration.keychainGroup)
                    if let saved = try shared.load(accountID: accountID) { try connect(saved, enrolled: false, credentialStore: shared) }
                }
            }
        } catch { self.error = safeFailure(error) }
        do {
            foregroundCapture = try ForegroundCaptureHost(directory: configuration.stateDirectory.appendingPathComponent("foreground-capture"), mainBundleID: configuration.mainBundleID)
            captureSnapshot = try foregroundCapture?.snapshot()
            let origins = try foregroundCapture?.journal.store.all(CaptureMaterialOrigin.self, namespace: "capture-material-origins") ?? []
            captureOrigins = Dictionary(uniqueKeysWithValues: origins.map { ($0.recordingID, $0) })
        } catch { captureFailure = safeFailure(error) }
        reloadConversations()
        Task { [weak self] in
            guard let self else { return }
            await self.cliInstaller.setObserver { [weak self] in
                Task { @MainActor in
                    await self?.refreshCLIStatuses()
                    self?.notifyCLIChanged()
                }
            }
            await self.refreshCLIStatuses()
            let isSmoke = CommandLine.arguments.contains("--ui-smoke")
            if !isSmoke && self.autoInstallMissingCLIs {
                try? await Task.sleep(for: .seconds(2))
                await self.cliInstaller.ensureAllMissingInBackground()
                await self.refreshCLIStatuses()
            }
        }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                if let account = self?.account {
                    do { _ = try account.credential() }
                    catch { try? await account.deactivate(reason: "native_credential_expired_or_removed") }
                }
                if let self { await self.refreshAgent(); self.scheduleCloudSync() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
    private var keychain: DeviceCredentialStore {
        get throws { try DeviceCredentialStore.foreground(service: configuration.credentialService, bundleID: configuration.mainBundleID, backendOrigin: configuration.backendOrigin, allowLoopbackHTTP: configuration.development) }
    }
    private func connect(_ credential: DeviceCredential, enrolled: Bool, credentialStore: DeviceCredentialStore? = nil) throws {
        guard credential.expiresAt > Date() else { throw WorkbenchError.permission("账号凭据已失效，请重新登录。") }
        guard !connectionClosing, self.credential == nil, terminals.allSatisfy({ $0.runID == nil }) else { throw WorkbenchError.conflict("请先等待当前设备退出完成，再导入其他凭据。") }
        let store = try DurableStore(url: configuration.stateDirectory.appendingPathComponent("execution.sqlite"))
        if enrolled { try store.reactivateAccount(credential.accountID) }
        let saved = try credentialStore ?? keychain
        // This optional handle is constructed only after checking resolved signing.
        let shared = configuration.signingBlock == nil ? DeviceCredentialStore(service: configuration.credentialService, accessGroup: configuration.keychainGroup) : nil
        let development = configuration.tokenEnvironment != nil
        let account = AccountSession(credential: credential, store: store, load: {
            if development { return credential }
            guard let value = try saved.load(accountID: credential.accountID) else { throw WorkbenchError.permission("设备凭据已移除。") }; return value
        }, clear: {
            if !development {
                try saved.delete(accountID: credential.accountID)
                // An explicitly enabled signed Agent may hold the same device item.
                // Do not clear another device's credential if it has since changed.
                if let shared, let value = try shared.load(accountID: credential.accountID), value.deviceID == credential.deviceID { try shared.delete(accountID: credential.accountID) }
            }
        })
        let client = try BackendClient(baseURL: configuration.backendOrigin, allowLoopbackHTTP: configuration.development, invalidCredential: { reason in try? await account.deactivate(reason: reason) }, credential: { try account.credential() })
        account.onDeactivate { [weak self, weak account] in if let account { await self?.didDeactivate(account) } }
        verifiedActor = try store.get(JSONValue.self, namespace: "native-identity", key: credential.accountID)
        self.credential = credential; self.store = store; self.account = account; self.client = client
        conversationCatalog = try ConversationCatalog(store: store, accountID: account.accountID, deviceID: installationID)
        _ = try? conversationCatalog?.migrateAccountScopes()
        materialCatalog = nil; materialWorkspace = nil; adoptedMaterialSync = nil; materialSync = nil; assetUploads = nil; capturedMaterials = nil
        snapshotSync = ConversationSnapshotSync(client: client, catalog: conversationCatalog!, store: store)
        reloadConversations(); workbench.reload()
        for window in agentWindows { window.close() }; agentWindows = []
        credentialPresent = true; deviceLabel = "已连接 · " + String(credential.deviceID.suffix(8))
        Task { [weak self, weak account] in
            guard let self, let account else { return }
            do {
                let value = try await client.request(JSONValue.self, path: ["auth", "me"]).value
                guard self.account === account, value.object?["id"]?.string == account.accountID else { return }
                let actor: JSONValue = .object(["id": .string(account.accountID), "display_name": .string(String((value.object?["display_name"]?.string ?? "已连接账号").prefix(200))), "kind": .string("internal"), "is_admin": .bool(value.object?["is_admin"] == .bool(true))])
                try store.put(actor, namespace: "native-identity", key: account.accountID); self.verifiedActor = actor
                await self.workbench.publishIdentity(actor)
                for window in self.agentWindows { await window.surface.publishIdentity(actor) }
            } catch { /* Local work remains usable if identity refresh is offline. */ }
        }
    }
    private func didDeactivate(_ source: AccountSession) async {
        guard account === source, !connectionClosing else { return }
        connectionClosing = true; verifiedActor = nil; defer { connectionClosing = false }
        cloudSyncTask?.cancel(); cloudSyncTask = nil; cloudSyncID = nil; lastCloudSyncAt = nil; snapshotSync = nil; materialSync = nil; assetUploads = nil; capturedMaterials = nil; materialCatalog = nil; materialWorkspace = nil; adoptedMaterialSync = nil
        await chatAdapter.deactivate()
        guard account === source else { return }
        for window in agentWindows { window.close() }; agentWindows = []
        client?.cancelRequests()
        for pane in terminals { await pane.close() }
        terminals = []; hiddenTerminals = []; selectedTerminal = nil; conversationHistory = []; conversationCatalog = nil
        if let agent, configuration.signingBlock == nil,
           let directory = configuration.agentStateDirectory,
           let bytes = try? Data(contentsOf: directory.appendingPathComponent("config.json")),
           let enrolled = try? JSONDecoder().decode(AgentConfiguration.self, from: bytes),
           enrolled.accountID == source.accountID, enrolled.deviceID == source.deviceID {
            try? await agent.deactivate()
        }
        self.agent = nil; agentSnapshot = nil; captureSources = nil; credential = nil; credentialPresent = false; client = nil; account = nil; coordinators = [:]; provider = nil
        deviceLabel = "设备已退出"; v42Ready = false; UserDefaults.standard.removeObject(forKey: "fde.accountID"); UserDefaults.standard.removeObject(forKey: "fde.enrollmentID")
        v42AllowedReports = []; resourceReview = nil
        workbench.reload(); reloadConversations(); await management.clearSession()
    }
    func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }; busy = true; error = nil
        Task { do { try await work() } catch { self.error = safeFailure(error) }; busy = false }
    }
    private lazy var installationID: String = {
        if let existing = UserDefaults.standard.string(forKey: "fde.installationID"), !existing.isEmpty { return existing }
        let value = Identifiers.uuid7(); UserDefaults.standard.set(value, forKey: "fde.installationID"); return value
    }()
    private lazy var localActorID: String = {
        if let existing = UserDefaults.standard.string(forKey: "fde.localActorID") { return existing }
        let value = "local:" + Identifiers.uuid7(); UserDefaults.standard.set(value, forKey: "fde.localActorID"); return value
    }()
    private var nativeActorID: String { account?.accountID ?? localActorID }
    private var nativeActor: JSONValue {
        if let verifiedActor, verifiedActor.object?["id"]?.string == nativeActorID { return verifiedActor }
        return .object(["id": .string(nativeActorID), "display_name": .string(account == nil ? "本机工作区" : "已连接账号"), "kind": .string("internal"), "is_admin": .bool(false)])
    }
    private func currentMaterials() throws -> LocalMaterialCatalog {
        if let materialCatalog { return materialCatalog }
        let persistence = try DurableStore(url: configuration.stateDirectory.appendingPathComponent("local-materials.sqlite"))
        let materialsDir = configuration.stateDirectory.appendingPathComponent("materials")
        let catalog = try LocalMaterialCatalog(store: persistence, directory: materialsDir, scope: currentCatalog().namespace, cloudScope: account != nil)
        if let accountID = account?.accountID {
            _ = try? catalog.migrateAccountScopes(accountID: accountID, rootDirectory: materialsDir)
        }
        materialCatalog = catalog
        if let client { materialSync = LocalMaterialSync(catalog: catalog, client: client, allowedObjectHosts: configuration.allowedObjectHosts, allowLoopbackHTTP: configuration.development) }
        return catalog
    }
    private func currentMaterialWorkspace() throws -> LocalMaterialWorkspace {
        if let materialWorkspace { return materialWorkspace }
        let current = try currentMaterials()
        let anonymous: LocalMaterialCatalog
        if account == nil { anonymous = current }
        else {
            let scope = try ConversationCatalog(store: current.store, accountID: nil, deviceID: "local-installation", recoverInterrupted: false).namespace
            anonymous = try LocalMaterialCatalog(store: current.store, directory: configuration.stateDirectory.appendingPathComponent("materials"), scope: scope, cloudScope: false)
        }
        let workspace = try LocalMaterialWorkspace(current: current, anonymous: anonymous, accountID: account?.accountID)
        if let client, let adoption = workspace.adoption {
            adoptedMaterialSync = LocalMaterialSync(catalog: adoption.catalog, client: client, allowedObjectHosts: configuration.allowedObjectHosts, allowLoopbackHTTP: configuration.development)
        }
        materialWorkspace = workspace; return workspace
    }
    private func scopedMaterialAdapter(_ catalog: LocalMaterialCatalog) -> DesktopWorkbenchAdapter {
        let owner = nativeActorID
        return DesktopWorkbenchAdapter(catalog: { [weak self] in
            guard let self, self.nativeActorID == owner, !self.connectionClosing else { throw WorkbenchError.permission("identity_changed：账号已变化") }
            return catalog
        }, client: { [weak self] in self?.client }, uploads: { [weak self] in
            guard let self, self.nativeActorID == owner, !self.connectionClosing else { throw WorkbenchError.permission("identity_changed：账号已变化") }
            return try self.currentAssetUploads()
        })
    }
    private func materialOutput(_ value: LocalMaterial, catalog: LocalMaterialCatalog) throws -> JSONValue {
        var fields = try nativeJSON(value).object ?? [:]
        for key in ["storageName", "cloudRevision", "syncBlocked"] { fields.removeValue(forKey: key) }
        fields["sourceScope"] = .string(catalog.cloudScope ? "account" : "anonymous")
        fields["canAdopt"] = .bool(!catalog.cloudScope && account != nil)
        fields["localOnly"] = .bool(!catalog.cloudScope)
        if !catalog.cloudScope { fields["notice"] = .string("这是本机匿名原件。明确选择项目后，才会把独立私有副本同步到当前账号；原件继续保留。") }
        else if value.adoptedFromID != nil { fields["notice"] = .string("这是当前账号的独立副本，本机匿名原件继续保留。") }
        return .object(fields)
    }
    private func currentAssetUploads() throws -> LocalAssetUploadQueue {
        if let assetUploads { return assetUploads }
        guard let client, let account else { throw WorkbenchError.unavailable("not_connected：请先连接云端账号") }; _ = try account.credential()
        let value = try LocalAssetUploadQueue(catalog: currentMaterials(), client: client, allowedObjectHosts: configuration.allowedObjectHosts, allowLoopbackHTTP: configuration.development)
        assetUploads = value; return value
    }
    private func currentCapturedMaterials() throws -> CapturedMaterialSync {
        if let capturedMaterials { return capturedMaterials }
        guard let client, let account else { throw WorkbenchError.unavailable("not_connected：请先连接要归属的云端账号") }; _ = try account.credential()
        let materials = try currentMaterials()
        let value = try CapturedMaterialSync(client: client, store: materials.store, directory: materials.directory.appendingPathComponent("capture-copies"), allowedObjectHosts: configuration.allowedObjectHosts, allowLoopbackHTTP: configuration.development)
        capturedMaterials = value; return value
    }
    private func prepareCaptureCopies(_ captured: CapturedMaterialSync, owner: String) async throws {
        guard nativeActorID == owner else { return }
        let materials = try currentMaterials(), failureNamespace = try currentMaterials().namespace + ":capture-export-errors"
        for recording in allRecordings where !recording.localOnly {
            if let cloudSessionID = recording.cloudSessionID { _ = try await captured.provideCloudMapping(sourceID: recording.id, cloudSessionID: cloudSessionID) }
        }
        var firstFailure: Error?
        for sourceID in try await captured.pendingExports() {
            guard nativeActorID == owner, !Task.isCancelled else { return }
            let previousFailure = try materials.store.get(String.self, namespace: failureNamespace, key: sourceID)
            do {
                let parent = materials.directory.appendingPathComponent("capture-export").appendingPathComponent(sourceID)
                try FileDurability.makePrivateDirectory(parent)
                var recovered = false
                // Reconcile a successful native export whose XPC reply was interrupted.
                for candidate in try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).prefix(100) where FileManager.default.fileExists(atPath: candidate.appendingPathComponent("manifest.json").path) {
                    if (try? await captured.provideExport(sourceID: sourceID, exportedDirectory: candidate)) != nil { recovered = true; break }
                }
                if recovered { try materials.store.removeDocument(namespace: failureNamespace, key: sourceID) }
                if !recovered {
                    if previousFailure != nil { continue } // retry requires a new user selection or a completed export to reconcile
                    let exported = try await exportCaptureOriginals(sourceID, to: parent)
                    guard nativeActorID == owner, !Task.isCancelled else { return }
                    _ = try await captured.provideExport(sourceID: sourceID, exportedDirectory: exported.directory)
                }
            } catch {
                try materials.store.put(safeFailure(error), namespace: failureNamespace, key: sourceID)
                if firstFailure == nil { firstFailure = error }
            }
        }
        if let firstFailure { throw firstFailure }
    }
    private func scheduleCloudSync() {
        guard let account, !connectionClosing, cloudSyncTask == nil, lastCloudSyncAt.map({ Date().timeIntervalSince($0) >= 10 }) ?? true else { return }
        do { _ = try account.credential(); _ = try currentMaterialWorkspace() } catch { return }
        let snapshots = snapshotSync, materials = materialSync, adopted = adoptedMaterialSync, uploads = try? currentAssetUploads(), captures = try? currentCapturedMaterials(), owner = nativeActorID, generation = UUID()
        cloudSyncID = generation; lastCloudSyncAt = Date()
        cloudSyncTask = Task { [weak self] in
            defer { if self?.cloudSyncID == generation { self?.cloudSyncTask = nil; self?.cloudSyncID = nil } }
            var failed = false
            do { try Task.checkCancellation(); try await snapshots?.synchronize() } catch { failed = true }
            if Task.isCancelled { return }
            do { try await materials?.synchronize() } catch { failed = true }
            if Task.isCancelled { return }
            do { try await adopted?.synchronize() } catch { failed = true }
            if Task.isCancelled { return }
            do { try await uploads?.synchronize() } catch { failed = true }
            if Task.isCancelled { return }
            if let captures {
                do { try await self?.prepareCaptureCopies(captures, owner: owner) } catch { failed = true }
                if Task.isCancelled { return }
                do { try await captures.synchronize() } catch { failed = true }
            }
            if failed, let self, self.nativeActorID == owner { self.notice = "资料和会话已保存在本机；云端同步稍后继续。" }
        }
    }
    private func handleWorkbench(_ request: WorkbenchBridgeRequest) async throws -> JSONValue {
        guard !connectionClosing else { throw WorkbenchError.unavailable("正在切换工作区") }
        let owner = nativeActorID
        if request.op == "bootstrap" {
            return .object(["actor": nativeActor, "cloudConnected": .bool(client != nil), "backendOrigin": .string(configuration.backendOrigin.absoluteString), "webOrigin": .string(configuration.webOrigin.absoluteString)])
        }
        guard request.expectedActorID == owner else { throw WorkbenchError.permission("identity_changed：工作区身份已变化，请重新载入") }
        let result: JSONValue
        switch request.op {
        case "openCloud": page = .management; result = .object(["opened": .bool(true)])
        case "openSettings":
            page = .settings
            if captureSnapshot != nil { loadCaptureSources() }
            result = .object(["opened": .bool(true)])
        case "openSync": page = .sync; result = .object(["opened": .bool(true)])
        case "openTerminal": openLocalTerminal(); result = .object(["opened": .bool(true)])
        case "nativeLogin": loginNative(); result = .object(["started": .bool(true)])
        case "capturePromptClaim":
            guard page == .workbench, NSApp.isActive, workbench.webView.window?.isVisible == true, let id = request.materialID else { return .object(["claimed": .bool(false)]) }
            let catalog = try currentMaterials(), namespace = try currentMaterials().namespace + ":capture-prompts"
            let claimed = try catalog.store.transaction {
                guard try catalog.store.get(String.self, namespace: namespace, key: "pending") == id,
                      try catalog.store.get(Bool.self, namespace: namespace, key: "claimed:" + id) != true else { return false }
                try catalog.store.put(true, namespace: namespace, key: "claimed:" + id)
                try catalog.store.removeDocument(namespace: namespace, key: "pending"); return true
            }
            result = .object(["claimed": .bool(claimed)])
        case "status":
            var capture: [String: JSONValue] = ["available": .bool(foregroundCapture != nil), "state": .string(captureSnapshot?.status.recordingState.rawValue ?? "stopped")]
            if let id = captureSnapshot?.activeSessionID, allRecordings.contains(where: { $0.id == id }) { capture["activeSessionID"] = .string(id) }
            if let pending = try currentMaterials().store.get(String.self, namespace: currentMaterials().namespace + ":capture-prompts", key: "pending") { capture["pendingAssignmentID"] = .string(pending) }
            if foregroundCapture == nil { capture["notice"] = .string(captureFailure ?? "本机采集暂不可用") }
            result = .object(["actor": nativeActor, "cloudConnected": .bool(client != nil), "capture": .object(capture), "pendingMaterials": .integer(Int64(try currentMaterialWorkspace().catalogs.filter { $0.cloudScope }.flatMap { try $0.all() }.filter { ["pending", "error"].contains($0.syncState) }.count))])
        case "captureStart":
            guard ["screen", "audio"].contains(request.mode ?? "") else { throw WorkbenchError.invalid("请选择录音或录屏") }
            quickStartCapture(mode: request.mode!); result = .object(["started": .bool(true)])
        case "captureStop", "capturePause":
            try await finishForegroundCapture(pause: request.op == "capturePause")
            result = .object(["requested": .bool(true)])
        case "captureMark":
            guard let foregroundCapture, let id = captureSnapshot?.activeSessionID, allRecordings.contains(where: { $0.id == id }), captureSnapshot?.status.recordingState == .recording else { throw WorkbenchError.unavailable("没有活动录制") }
            let marker = try foregroundCapture.mark(id, text: request.text?.isEmpty == false ? request.text! : "标记")
            await refreshAgent(); result = try nativeJSON(marker)
        case "materialsList":
            let workspace = try currentMaterialWorkspace()
            var items: [JSONValue] = []
            for catalog in workspace.catalogs {
                for value in try catalog.all() where request.projectID == nil || value.projectID == request.projectID {
                    items.append(try materialOutput(value, catalog: catalog))
                }
            }
            var fields: [String: JSONValue] = [:]
            for recording in allRecordings {
                let material = await captureMaterial(recording)
                if request.projectID == nil || material.object?["projectID"]?.string == request.projectID { items.append(material) }
            }
            fields["items"] = .array(items); result = .object(fields)
        case "materialRead", "materialPreview", "materialOpen", "materialAssign":
            if let recording = allRecordings.first(where: { $0.id == request.materialID }) {
                if request.op == "materialRead" { result = .object(["material": await captureMaterial(recording), "markers": try nativeJSON(recording.markers)]) }
                else if request.op == "materialPreview" { result = try await openCapturePreview(recording.id) }
                else if request.op == "materialAssign" {
                    guard [.stopped, .interrupted].contains(recording.state) else { throw WorkbenchError.conflict("请先停止并封存录制，再选择项目") }
                    let helper = try currentCapturedMaterials()
                    _ = try await helper.enqueue(sourceID: recording.id, cloudSessionID: recording.cloudSessionID, exportedDirectory: nil, projectID: request.projectID, expectedRevision: request.revision, localOnly: recording.localOnly)
                    let materials = try currentMaterials()
                    try materials.store.removeDocument(namespace: materials.namespace + ":capture-export-errors", key: recording.id)
                    lastCloudSyncAt = nil
                    result = await captureMaterial(recording)
                }
                else { result = .object(["opened": .bool(try await exportCapture(recording.id))]) }
            } else {
                let workspace = try currentMaterialWorkspace(), id = request.materialID ?? ""
                if request.op == "materialAssign" {
                    let value = try await Task.detached(priority: .userInitiated) { try workspace.assign(id, projectID: request.projectID.flatMap { $0.isEmpty ? nil : $0 }, revision: request.revision) }.value
                    result = try materialOutput(value, catalog: workspace.catalog(for: value.id)); lastCloudSyncAt = nil
                } else {
                    let catalog = try workspace.catalog(for: id)
                    let response = try await scopedMaterialAdapter(catalog).handle(request)
                    if request.op == "materialRead" {
                        var fields = response.object ?? [:]; fields["material"] = try materialOutput(catalog.record(id), catalog: catalog); result = .object(fields)
                    } else { result = response }
                }
            }
        case "materialSave":
            let workspace = try currentMaterialWorkspace()
            let catalog = try request.materialID.map { try workspace.catalog(for: $0) } ?? workspace.current
            guard catalog.cloudScope || request.projectID?.isEmpty != false else { throw WorkbenchError.permission("匿名原件请先保存，再通过归入项目创建账号副本") }
            let value = try catalog.saveNote(id: request.materialID, title: request.title ?? "", text: request.text ?? "", revision: request.revision, projectID: request.projectID, sourceURL: request.sourceURL, sourceReference: request.sourceReference)
            result = try materialOutput(value, catalog: catalog)
        case "assetUpload":
            if let id = request.materialID { result = try await scopedMaterialAdapter(currentMaterialWorkspace().catalog(for: id)).handle(request) }
            else { result = try await workbenchAdapter.handle(request) }
        default: result = try await workbenchAdapter.handle(request)
        }
        guard nativeActorID == owner, !connectionClosing else { throw WorkbenchError.permission("identity_changed：工作区身份已变化") }
        scheduleCloudSync(); return result
    }
    private func nativeJSON<T: Encodable>(_ value: T) throws -> JSONValue {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return try JSONDecoder().decode(JSONValue.self, from: encoder.encode(value))
    }
    private func captureMaterial(_ recording: NativeRecordingSummary) async -> JSONValue {
        let time = ISO8601DateFormatter().string(from: recording.startedAt)
        var fields: [String: JSONValue] = ["id": .string(recording.id), "title": .string("现场录制 · " + recording.startedAt.formatted(date: .abbreviated, time: .shortened)), "kind": .string("capture"), "fileName": .string("capture-" + recording.id), "mimeType": .string("application/vnd.fde.capture"), "byteCount": .integer(recording.localBytes), "createdAt": .string(time), "updatedAt": .string(time), "revision": .integer(1), "syncState": .string(recording.localOnly ? "local" : "pending"), "localOnly": .bool(recording.localOnly), "state": .string(recording.state.rawValue)]
        if foregroundCapture?.contains(recording.id) == true {
            if let origin = captureOrigins[recording.id] {
                fields["sourceScope"] = .string(origin.accountID == nil ? "anonymous" : "account")
                fields["canAdopt"] = .bool(account != nil)
            } else {
                fields["sourceScope"] = .string("untraced")
                fields["notice"] = .string("这是旧版本本机录制，历史账号来源未追溯。仅在明确选择项目后同步独立私有副本。")
            }
        }
        if let helper = try? currentCapturedMaterials(), let assignment = try? await helper.assignment(sourceID: recording.id) {
            fields["projectID"] = assignment.projectID.map(JSONValue.string) ?? .null
            fields["revision"] = .integer(Int64(assignment.revision)); fields["syncState"] = .string(assignment.syncState)
            if let id = assignment.cloudInboxID { fields["cloudID"] = .string(id) }
            if let code = assignment.errorCode { fields["syncError"] = .string(code) }
            if recording.localOnly, assignment.projectID != nil { fields["notice"] = .string("已保存项目选择；云端使用当前账号的独立副本，原录制仍保留在本机。") }
        }
        if let materials = try? currentMaterials(), let failure = try? materials.store.get(String.self, namespace: materials.namespace + ":capture-export-errors", key: recording.id) {
            fields["syncState"] = .string("error"); fields["syncError"] = .string(failure)
        }
        return .object(fields)
    }
    private func exportCapture(_ id: String) async throws -> Bool {
        guard allRecordings.contains(where: { $0.id == id }) else { throw WorkbenchError.permission("录制不属于当前账号或本机匿名空间") }
        let panel = NSOpenPanel(); panel.title = "导出已封存的录制副本"; panel.prompt = "导出到此目录"; panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let directory = panel.url else { return false }
        let exported = try await exportCaptureOriginals(id, to: directory)
        if let foregroundCapture, foregroundCapture.contains(id) {
            do {
                let playable = try await foregroundCapture.playback(id)
                try FileManager.default.copyItem(at: playable.url, to: exported.directory.appendingPathComponent(playable.url.lastPathComponent))
                let timing = try JSONEncoder().encode(playable.markers)
                try FileDurability.writeAtomically(timing, to: exported.directory.appendingPathComponent("playback-markers.json"))
            } catch {
                NSWorkspace.shared.activateFileViewerSelecting([exported.directory])
                throw WorkbenchError.unavailable("原始分片已导出；可播放文件生成失败，原件保留。" + safeFailure(error))
            }
        }
        NSWorkspace.shared.activateFileViewerSelecting([exported.directory]); return true
    }
    func exportRecording(_ id: String) { perform { [self] in _ = try await exportCapture(id) } }
    func markRecording(_ text: String) {
        perform { [self] in guard let foregroundCapture, let id = captureSnapshot?.activeSessionID, allRecordings.contains(where: { $0.id == id }) else { throw WorkbenchError.unavailable("没有当前账号可标记的录制") }; _ = try foregroundCapture.mark(id, text: text.isEmpty ? "标记" : text); await refreshAgent() }
    }
    func openLocalTerminal() {
        let panel = NSOpenPanel(); panel.title = "选择终端工作目录"; panel.prompt = "打开终端"; panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        do {
            let session = try TerminalSession(executable: URL(fileURLWithPath: "/bin/zsh"), arguments: ["-l"], directory: directory)
            let catalog = try currentCatalog()
            let record = LocalConversation(title: directory.lastPathComponent, tool: "shell", workspace: directory.path)
            try catalog.save(record)
            addTerminal(TerminalPane(title: record.title, detail: directory.path, session: session, conversationID: record.id, catalog: catalog))
        } catch { self.error = safeFailure(error) }
    }
    var defaultCaptureScreen: String {
        get { UserDefaults.standard.string(forKey: "fde.capture.screen") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "fde.capture.screen"); objectWillChange.send() }
    }
    var defaultCaptureSystemAudio: Bool {
        get { UserDefaults.standard.object(forKey: "fde.capture.systemAudio") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "fde.capture.systemAudio"); objectWillChange.send() }
    }
    var defaultCaptureMicrophone: String {
        get { UserDefaults.standard.string(forKey: "fde.capture.microphone") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "fde.capture.microphone"); objectWillChange.send() }
    }
    var defaultCaptureCamera: String {
        get { UserDefaults.standard.string(forKey: "fde.capture.camera") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "fde.capture.camera"); objectWillChange.send() }
    }
    func showCapture(_ mode: String) {
        captureMode = mode
        quickStartCapture(mode: mode)
    }
    func quickStartCapture(mode: String) {
        captureMode = mode
        let currentState = captureSnapshot?.status.recordingState ?? .stopped
        if currentState == .paused {
            let active = captureSnapshot?.activeSources ?? [:]
            startRecording(
                screen: active["screen"] ?? "",
                systemAudio: active["system_audio"] != nil,
                microphone: active["microphone"] ?? "",
                camera: active["camera"] ?? "",
                resume: true
            )
            return
        }
        if currentState == .recording { return }
        perform { [self] in
            guard let foregroundCapture else { throw WorkbenchError.unavailable(captureFailure ?? "本机采集未就绪") }
            let sources = try await foregroundCapture.sources()
            captureSources = sources
            var screen = ""
            var mic = ""
            let cam = mode == "screen" ? defaultCaptureCamera : ""
            if mode == "audio" {
                let mics = sources.sources.filter { $0.kind == "microphone" }
                if !defaultCaptureMicrophone.isEmpty && mics.contains(where: { $0.id == defaultCaptureMicrophone }) {
                    mic = defaultCaptureMicrophone
                } else if let firstMic = mics.first {
                    mic = firstMic.id
                }
                guard !mic.isEmpty else {
                    page = .settings
                    throw WorkbenchError.unavailable("未找到可用麦克风，请先在「设置 → 录音与录屏」授权麦克风。")
                }
            } else {
                let displays = sources.sources.filter { ["display", "window"].contains($0.kind) }
                if !defaultCaptureScreen.isEmpty && displays.contains(where: { ($0.kind + ":" + $0.id) == defaultCaptureScreen }) {
                    screen = defaultCaptureScreen
                } else if let firstDisplay = displays.first(where: { $0.kind == "display" }) ?? displays.first {
                    screen = firstDisplay.kind + ":" + firstDisplay.id
                }
                let mics = sources.sources.filter { $0.kind == "microphone" }
                if !defaultCaptureMicrophone.isEmpty && mics.contains(where: { $0.id == defaultCaptureMicrophone }) {
                    mic = defaultCaptureMicrophone
                }
                guard sources.screenAllowed && !screen.isEmpty else {
                    page = .settings
                    throw WorkbenchError.unavailable("尚未授权屏幕录制，请先在「设置 → 录音与录屏」完成授权。")
                }
            }
            guard ![RecordingState.recording, .paused].contains(agentSnapshot?.status.recordingState ?? .stopped) else {
                throw WorkbenchError.conflict("后台 Agent 仍在录制；请先停止该会话")
            }
            let parts = screen.split(separator: ":")
            let display = parts.first == "display" ? parts.last.flatMap { UInt32($0) } : nil
            let window = parts.first == "window" ? parts.last.flatMap { UInt32($0) } : nil
            let request = NativeRecordingRequest(
                displayID: display,
                windowID: window,
                systemAudio: defaultCaptureSystemAudio && !screen.isEmpty,
                microphoneDeviceID: mic.isEmpty ? nil : mic,
                cameraDeviceID: cam.isEmpty ? nil : cam,
                confirmedAt: Date(),
                resumeSessionID: nil
            )
            let originOwner = account?.accountID, previousSession = foregroundCapture.capture.activeSessionID
            do { try await foregroundCapture.start(request) }
            catch {
                if let id = foregroundCapture.capture.activeSessionID, id != previousSession, captureOrigins[id] == nil {
                    captureOrigins[id] = CaptureMaterialOrigin(recordingID: id, accountID: originOwner)
                    try? rememberCaptureOrigin(id, accountID: originOwner)
                }
                await refreshAgent(); throw error
            }
            if let id = foregroundCapture.capture.activeSessionID {
                try? rememberCaptureOrigin(id, accountID: originOwner)
            }
            await refreshAgent()
        }
    }
    func openAgentWindow() throws {
        guard let handler = workbench.onAgentRequest, let workbenchHandler = workbench.onWorkbenchRequest else { throw WorkbenchError.unavailable("本地工作台未就绪") }
        agentWindows.removeAll { $0.window?.isVisible != true }
        guard agentWindows.count < 8 else { throw WorkbenchError.unavailable("请先关闭一个工作台窗口，会话仍会保留") }
        agentWindows.append(AgentWindow(handler: handler, workbenchHandler: { request in
            if request.op == "capturePromptClaim" { return .object(["claimed": .bool(false)]) }
            return try await workbenchHandler(request)
        }, intentHandler: { [weak self] intent in self?.receive(intent) }))
    }
    func openQuickCapture(_ action: String) {
        guard ["import", "note"].contains(action) else { return }; page = .workbench
        bringWorkbenchToFront?()
        Task { do { _ = try await workbench.webView.callAsyncJavaScript("if(location.protocol === 'fde-workbench:' && location.hostname === 'local') window.dispatchEvent(new CustomEvent('fde-quick-capture',{detail:action}));", arguments: ["action": action], in: nil, contentWorld: .page) } catch { self.error = "请等待工作台加载完成后重试。" } }
    }
    func currentCatalog() throws -> ConversationCatalog {
        if let conversationCatalog { return conversationCatalog }
        let local = try DurableStore(url: configuration.stateDirectory.appendingPathComponent("local-conversations.sqlite"))
        let catalog = try ConversationCatalog(store: local, accountID: nil, deviceID: "local-installation")
        conversationCatalog = catalog; return catalog
    }
    func refreshCLIStatuses() async {
        cliStatuses = await cliInstaller.allStatuses()
    }
    func installCLI(_ rawTool: String) {
        guard let tool = LocalCLITool(rawValue: rawTool), tool != .shell else { return }
        Task {
            _ = await cliInstaller.startInstall(tool)
            await refreshCLIStatuses()
        }
    }
    func installAllMissingCLIs() {
        Task {
            await cliInstaller.ensureAllMissingInBackground()
            await refreshCLIStatuses()
        }
    }
    private func notifyCLIChanged() {
        Task {
            _ = try? await workbench.webView.callAsyncJavaScript(
                "if(location.protocol === 'fde-workbench:' && location.hostname === 'local') window.dispatchEvent(new Event('fde-cli-changed'));",
                arguments: [:], in: nil, contentWorld: .page
            )
        }
    }
    func reloadConversations() { do { conversationHistory = try currentCatalog().all() } catch { self.error = safeFailure(error) } }
    func openConversation(_ record: LocalConversation) {
        if let pane = terminals.first(where: { $0.conversationID == record.id }) { hiddenTerminals.remove(pane.id); selectedTerminal = pane.id; page = .terminal; return }
        do {
            let catalog = try currentCatalog()
            if try catalog.messageData(record.id) != nil {
                page = .workbench
                workbench.reload(fragment: "/agents?conversation=" + record.id)
            } else { addTerminal(TerminalPane(title: record.title, detail: record.workspace, session: nil, conversationID: record.id, catalog: catalog)) }
        } catch { self.error = safeFailure(error) }
    }
    func addTerminal(_ pane: TerminalPane) { pane.onHistoryChange = { [weak self] in self?.reloadConversations() }; terminals.append(pane); selectedTerminal = pane.id; page = .terminal; reloadConversations() }
    func closeTerminal(_ pane: TerminalPane) {
        hiddenTerminals.insert(pane.id)
        selectedTerminal = terminals.last(where: { !hiddenTerminals.contains($0.id) })?.id
        reloadConversations()
    }
    func stopTerminal(_ pane: TerminalPane) {
        let alert = NSAlert(); alert.messageText = "断开此终端？"; alert.informativeText = pane.runID == nil ? "本地 shell 会结束，未保存的工作请先保存。" : "将断开本机终端连接。远程任务不会被自动认定为完成。"
        alert.addButton(withTitle: "断开终端"); alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await pane.close(); reloadConversations() }
    }
    func receive(_ intent: ExecutionIntent) {
        NSApp.activate(ignoringOtherApps: true)
        perform { [self] in
            guard let client, let account else { page = .settings; throw WorkbenchError.unavailable("先连接设备凭据，再确认此执行意图。") }
            let validated = try await ExecutionAuthorization.resolve(intent, client: client, accountID: account.accountID, deviceID: account.deviceID)
            if intent.action == .open, let pane = terminals.first(where: { $0.runID == intent.runID && $0.live }) { hiddenTerminals.remove(pane.id); selectedTerminal = pane.id; page = .terminal; return }
            intentReview = IntentReview(execution: validated)
        }
    }
    func receive(url: URL) {
        if url.scheme == NativeLoginTransaction.callbackScheme {
            // AuthenticationServices owns the active callback. Never enroll from
            // an unsolicited application URL or persist its code in app state.
            if !nativeLoginInProgress { error = "登录回调已失效，请从账号设置重新登录。" }
            return
        }
        do { receive(try ExecutionIntent.deepLink(url)) } catch { self.error = safeFailure(error) }
    }
    func confirmExecution(_ review: IntentReview) {
        perform { [self] in
            guard let client, let account, let store else { throw WorkbenchError.unavailable("设备连接已失效。") }
            let validated = review.execution
            var coordinator = coordinators[validated.binding.id]
            if coordinator == nil {
                let implementation: any ExecutionProvider
                if validated.run.provider == "local_pty" {
                    let panel = NSOpenPanel(); panel.title = "选择绑定的 Git 仓库"; panel.message = "将核验 origin 与服务端绑定一致：\n" + validated.binding.repositoryRemote; panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "核验仓库"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    implementation = try LocalPtyProvider(repository: url)
                } else if validated.run.provider == "vibe42", let provider { implementation = provider }
                else { throw WorkbenchError.unavailable("Vibe42 尚未通过版本、哈希、身份及目标能力核验。请在设置中加载已审阅的可信矩阵；不会自动登录。") }
                coordinator = try ExecutionCoordinator(client: client, store: store, providers: [validated.run.provider: implementation], account: account)
                coordinators[validated.binding.id] = coordinator
            }
            let native = try requireCoordinator(coordinator)
            await native.setObserver { [weak self] runID, event in
                if event.state == "waiting_for_person" || event.needsConfirmation {
                    Task { @MainActor in self?.notify(key: "execution:" + runID, title: "执行需要你的确认", body: "在 Mac 终端查看当前执行状态。") }
                }
            }
            let intent = try ExecutionIntent.deepLink(URL(string: "fdewb://execution/\(validated.run.id)/\(validated.action.rawValue)")!)
            let latest = try await native.resolve(intent)
            guard latest.binding == validated.binding, latest.run.taskID == validated.run.taskID, latest.run.agent == validated.run.agent else { throw WorkbenchError.conflict("任务或执行目标已变化，请重新打开并确认。") }
            let authorized = try ExecutionAuthorization.confirmFromNativeHost(latest)
            let session: TerminalSession
            if latest.action == .start { let handle = try await native.start(authorized); session = try await native.attachStarted(handle) }
            else { session = try await native.open(authorized) }
            intentReview = nil
            let catalog = try currentCatalog()
            var record = try catalog.all().first(where: { $0.runIDs.contains(latest.run.id) }) ?? LocalConversation(title: "\(latest.run.agent) · \(latest.binding.workspace ?? "本机")", tool: latest.run.agent, workspace: latest.binding.workspace ?? "本机", projectID: latest.run.projectID, runID: latest.run.id)
            record.state = .running; try catalog.save(record)
            addTerminal(TerminalPane(title: record.title, detail: "运行 " + latest.run.id, session: session, runID: latest.run.id, coordinator: native, executionProvider: latest.run.provider, conversationID: record.id, catalog: catalog))
        }
    }
    func prepareBrief(for pane: TerminalPane, versionIDs: [String]) {
        perform { [self] in
            guard let runID = pane.runID, let coordinator = pane.coordinator else { throw WorkbenchError.unavailable("此终端没有关联服务端执行。") }
            for id in versionIDs { try Identifiers.requireUUID7(id) }
            let brief = try await coordinator.prepareBrief(runID: runID, fields: .object(["version_ids": .array(versionIDs.map(JSONValue.string))]), key: Identifiers.uuid7())
            briefReview = BriefReview(brief: brief, coordinator: coordinator, canSend: pane.executionProvider == "vibe42")
        }
    }
    func sendBrief(_ review: BriefReview) {
        perform { [self] in try await review.coordinator.sendReviewedBrief(review.brief, confirmedSHA256: review.brief.sha256, key: review.sendKey); briefReview = nil; notice = "已发送确认过的简报。" }
    }
    func openDevicePage() { NSWorkspace.shared.open(configuration.webOrigin.appendingPathComponent("settings/devices")) }
    func loginNative() {
        perform { [self] in
            guard credential == nil, !connectionClosing else { throw WorkbenchError.conflict("请先退出当前账号。") }
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { throw WorkbenchError.unavailable("请在主窗口中发起登录。") }
            nativeLoginInProgress = true; defer { nativeLoginInProgress = false }
            let credential = try await nativeLoginSession.login(backendOrigin: configuration.backendOrigin, allowLoopbackHTTP: configuration.development, window: window)
            nativeLoginInProgress = false
            try await acceptCredential(credential)
        }
    }
    func cancelNativeLogin() { if nativeLoginInProgress { nativeLoginSession.cancel() } }
    private func acceptCredential(_ credential: DeviceCredential) async throws {
        guard self.credential == nil, !connectionClosing else { throw WorkbenchError.conflict("账号状态已变化，请重新登录。") }
        // A successful exchange/import is a user-authorized foreground enrollment.
        // Persist only in this app's private, API-origin-scoped Keychain service.
        let destination = try keychain
        try destination.save(credential)
        connectionClosing = true
        await chatAdapter.deactivate()
        for pane in terminals { await pane.close() }
        terminals = []; hiddenTerminals = []; selectedTerminal = nil
        connectionClosing = false
        do { try connect(credential, enrolled: true, credentialStore: destination) }
        catch { try? destination.delete(accountID: credential.accountID); throw error }
        UserDefaults.standard.set(credential.accountID, forKey: "fde.accountID")
        UserDefaults.standard.set(Identifiers.uuid7(), forKey: "fde.enrollmentID")
        notice = "账号已连接，主应用可同步云端资料。后台服务可在下方单独启用。"
    }
    func importCredential() {
        let panel = NSOpenPanel(); panel.title = "导入本机的一次性设备凭据"; panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform { [self] in
            let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
            let file = try DeviceEnrollmentFile(data: handle.read(upToCount: 16_385) ?? Data())
            let alert = NSAlert(); alert.messageText = "将此设备凭据保存到钥匙串？"; alert.informativeText = "账号：\(file.credential.accountID)\n设备：\(file.credential.deviceID)\n\n凭据仅供本机使用。导入后请自行安全移除下载文件。"; alert.addButton(withTitle: "保存并连接"); alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            guard credential == nil else { throw WorkbenchError.conflict("请先退出当前设备。") }
            let verifier = try BackendClient(baseURL: configuration.backendOrigin, allowLoopbackHTTP: configuration.development, credential: { file.credential })
            let identity = try await verifier.request(JSONValue.self, path: ["auth", "me"]).value
            guard identity.object?["id"]?.string == file.credential.accountID else { throw WorkbenchError.permission("凭据所属账号与文件声明不一致，未保存。") }
            let devices = try await verifier.request(JSONValue.self, path: ["devices"]).value
            guard let row = devices.object?["items"]?.array?.first(where: { $0.object?["id"]?.string == file.credential.deviceID }), row.object?["revoked"] != .bool(true) else { throw WorkbenchError.permission("凭据中的设备未在账号中有效登记，未保存。") }
            try await acceptCredential(file.credential)
        }
    }
    func loginWorkbench() { perform { [self] in guard let client else { throw WorkbenchError.unavailable("请先连接账号。") }; try await management.login(client: client); page = .management } }
    func signOut(revoke: Bool) {
        let alert = NSAlert(); alert.messageText = revoke ? "撤销此设备并退出？" : "退出此设备账号？"; alert.informativeText = "停止此账号的同步及关联执行连接。本机前台录制与本地材料会保留。"; alert.addButton(withTitle: revoke ? "撤销设备" : "退出账号"); alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform { [self] in
            guard let account, let client else { return }
            if revoke {
                let value = try await client.request(JSONValue.self, path: ["devices"]).value
                guard let row = value.object?["items"]?.array?.first(where: { $0.object?["id"]?.string == account.deviceID }), let revision = row.object?["revision"]?.integer else { throw WorkbenchError.conflict("无法取得设备当前版本；未发送撤销。") }
                try await account.revokeCurrentDevice(client: client, revision: Int(revision), key: Identifiers.uuid7())
            } else { try await account.deactivate(reason: "native_sign_out") }
        }
    }
    func refreshAgent() async {
        do { captureSnapshot = try foregroundCapture?.snapshot() }
        catch { captureFailure = safeFailure(error) }
        if configuration.signingBlock == nil {
            do {
                if agent == nil { agent = try NativeAgentClient(configuration: configuration) }
                agentSnapshot = try await agent?.snapshot(); agentFailure = nil
                if let directory = configuration.agentStateDirectory,
                   let bytes = try? Data(contentsOf: directory.appendingPathComponent("config.json")),
                   let config = try? JSONDecoder().decode(AgentConfiguration.self, from: bytes) { backgroundRecordingAccountID = config.accountID }
                else { backgroundRecordingAccountID = nil }
            } catch { agentFailure = "尚未连接受信任的后台 Agent。"; agentSnapshot = nil; agent = nil }
        }
        do {
            if !connectionClosing, ![RecordingState.recording, .paused, .prepared].contains(captureSnapshot?.status.recordingState ?? .stopped), let latest = allRecordings.filter({ [.stopped, .interrupted].contains($0.state) }).max(by: { $0.startedAt < $1.startedAt }) {
                let catalog = try currentMaterials(), namespace = try currentMaterials().namespace + ":capture-prompts"
                try catalog.store.transaction {
                    if try catalog.store.get(String.self, namespace: namespace, key: "observed") != latest.id {
                        try catalog.store.put(latest.id, namespace: namespace, key: "observed")
                        if try catalog.store.get(Bool.self, namespace: namespace, key: "claimed:" + latest.id) != true { try catalog.store.put(latest.id, namespace: namespace, key: "pending") }
                    }
                }
            }
            if let failure = agentSnapshot?.status.lastFailure { notify(key: "agent:" + failure, title: "后台处理需要检查", body: "打开文件同步查看当前状态。") }
        } catch { captureFailure = safeFailure(error) }
    }
    func enableAgent() {
        perform { [self] in
            guard configuration.signingBlock == nil, let state = configuration.agentStateDirectory, let group = configuration.appGroup, let team = configuration.teamID, let mach = configuration.machService, let keychainGroup = configuration.keychainGroup else { throw WorkbenchError.unavailable(configuration.signingBlock ?? "发布配置不完整") }
            var config: [String: Any] = ["backendURL": configuration.backendOrigin.absoluteString, "stateDirectory": state.absoluteString, "credentialService": configuration.credentialService, "credentialAccessGroup": keychainGroup, "appGroupIdentifier": group, "teamID": team, "mainBundleID": configuration.mainBundleID, "agentBundleID": configuration.agentBundleID, "machServiceName": mach, "requireSignedIPC": true, "allowLoopbackHTTP": false, "allowedObjectHosts": Array(configuration.allowedObjectHosts), "pollSeconds": 15, "pairings": []]
            if let credential, let account {
                _ = try account.credential()
                let enrollment = UserDefaults.standard.string(forKey: "fde.enrollmentID") ?? Identifiers.uuid7()
                UserDefaults.standard.set(enrollment, forKey: "fde.enrollmentID")
                config["accountID"] = credential.accountID; config["deviceID"] = credential.deviceID; config["enrollmentID"] = enrollment
            } else { config["localCaptureOnly"] = true }
            let bytes = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
            let decoded = try JSONDecoder().decode(AgentConfiguration.self, from: bytes); try decoded.validate()
            let service = SMAppService.agent(plistName: configuration.agentBundleID + ".plist")
            if service.status == .enabled, let agent {
                guard agentSnapshot?.status.recordingState != .recording && agentSnapshot?.status.recordingState != .paused else { throw WorkbenchError.conflict("请先停止并封存当前录制，再更新后台连接配置") }
                try await agent.prepareForUpdate(); try await service.unregister(); self.agent = nil
            }
            if let credential, let account {
                _ = try account.credential()
                // Sharing is authorized only by this explicit Enable action, after
                // the existing signature, App Group and XPC configuration checks.
                try DeviceCredentialStore(service: configuration.credentialService, accessGroup: keychainGroup).save(credential)
            }
            try FileDurability.writeAtomically(bytes, to: state.appendingPathComponent("config.json"))
            if service.status != .enabled { try AgentRegistration.registerAgentAfterNativeEnable(plistName: configuration.agentBundleID + ".plist") }
            notice = "已提交本机服务启用请求。如需批准，请在系统设置的登录项中完成。"; await refreshAgent()
        }
    }
    func disableAgent() {
        let alert = NSAlert(); alert.messageText = "停止并停用后台 Agent？"; alert.informativeText = "当前录制将先封存。暂停后台同步与自动启动，保留全部队列和本地资料。"; alert.addButton(withTitle: "停止并停用"); alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform { [self] in
            guard configuration.signingBlock == nil, let agent else { throw WorkbenchError.unavailable("先连接并确认后台 Agent 状态，再停用。") }
            try await agent.prepareForUpdate()
            try await SMAppService.agent(plistName: configuration.agentBundleID + ".plist").unregister()
            self.agent = nil; agentSnapshot = nil; notice = "后台 Agent 已停止并取消自动启动，资料和队列保留。"
        }
    }
    func pairDirectory(projectID: String, mode: SyncMode, renewPairingID: String? = nil) {
        guard let credential, let agent else { error = agentBlock ?? "后台 Agent 未连接。"; return }
        do { try Identifiers.requireUUID7(projectID) } catch { self.error = "项目 ID 必须是工作台中的 UUIDv7。"; return }
        let panel = NSOpenPanel(); panel.title = "选择资料目录"; panel.message = "使用普通本地资料目录；Git、云盘、包、秘密文件和链接不会作为资料上传。"; panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "配对资料目录"
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        var recoveryDirectory: URL?
        let existing = agentSnapshot?.pairings.first { $0.id == renewPairingID }
        let materialVolume = try? directory.resourceValues(forKeys: [.volumeURLKey]).volume
        let stateVolume = try? configuration.agentStateDirectory?.resourceValues(forKeys: [.volumeURLKey]).volume
        if existing?.managedBookmark != nil || (renewPairingID == nil && materialVolume != stateVolume) {
            let recovery = NSOpenPanel(); recovery.title = "选择同卷保全目录"; recovery.canChooseDirectories = true; recovery.canChooseFiles = false; recovery.canCreateDirectories = true; recovery.prompt = "使用保全目录"
            recovery.message = existing.map { "重新选择原保全目录：\n" + $0.managedDirectory.path } ?? "请选择资料所在卷上的另一个目录，且不在资料目录内。原实体与冲突副本将在此保留。"
            guard recovery.runModal() == .OK, let selected = recovery.url else { return }; recoveryDirectory = selected
        }
        perform { [self] in
            try await agent.pair(NativePairingRequest(directory: directory, accountID: credential.accountID, projectID: projectID, mode: mode, renewPairingID: renewPairingID, recoveryDirectory: recoveryDirectory)); await refreshAgent(); notice = renewPairingID == nil ? "目录已配对，后台将建立基线并检查资料。" : "目录授权已更新，原有基线与保全内容保持不变。"
        }
    }
    func loadProjects() {
        perform { [self] in
            guard let client else { throw WorkbenchError.unavailable("请先连接设备。") }
            var after: String?; var seen: Set<String> = []; var result: [ProjectChoice] = []
            repeat {
                var query = [URLQueryItem(name: "limit", value: "100")]
                if let after { query.append(URLQueryItem(name: "after", value: after)) }
                let page = try await client.request(JSONValue.self, path: ["projects"], query: query).value
                guard let items = page.object?["items"]?.array else { throw WorkbenchError.invalid("Project list response") }
                for item in items { if let id = item.object?["id"]?.string, let name = item.object?["name"]?.string { try Identifiers.requireUUID7(id); result.append(ProjectChoice(id: id, name: name)) } }
                after = page.object?["next_cursor"]?.string
                if let after, !seen.insert(after).inserted { throw WorkbenchError.invalid("Project pagination repeated") }
                guard result.count <= 10_000 else { throw WorkbenchError.unavailable("项目过多，请在工作台复制目标项目 ID。") }
            } while after != nil
            projects = result
        }
    }
    func synchronize() { perform { [self] in guard let agent else { throw WorkbenchError.unavailable(agentBlock ?? "后台 Agent 未连接。") }; try await agent.synchronize(); await refreshAgent() } }
    func restore(pairingID: String, conflict: SyncConflict) {
        let alert = NSAlert(); alert.messageText = "将保全副本恢复为新文件"; alert.informativeText = "输入相对于资料目录的新路径。已有文件不会被覆盖。"; let input = NSTextField(string: conflict.path + ".recovered"); input.frame = NSRect(x: 0, y: 0, width: 380, height: 24); alert.accessoryView = input; alert.addButton(withTitle: "恢复副本"); alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform { [self] in guard let agent else { throw WorkbenchError.unavailable("后台 Agent 未连接。") }; try await agent.restore(NativeConflictRestoreRequest(pairingID: pairingID, conflictID: conflict.id, newPath: input.stringValue)); await refreshAgent() }
    }
    func loadCaptureSources() { perform { [self] in guard let foregroundCapture else { throw WorkbenchError.unavailable(captureFailure ?? "本机采集未就绪") }; captureSources = try await foregroundCapture.sources() } }
    func requestPermission(_ kind: NativePermissionKind) { perform { [self] in guard let foregroundCapture else { throw WorkbenchError.unavailable(captureFailure ?? "本机采集未就绪") }; await foregroundCapture.permission(kind); captureSources = try await foregroundCapture.sources() } }
    func startRecording(screen: String, systemAudio: Bool, microphone: String, camera: String, resume: Bool) {
        perform { [self] in
            guard let foregroundCapture else { throw WorkbenchError.unavailable(captureFailure ?? "本机采集未就绪") }
            guard ![RecordingState.recording, .paused].contains(agentSnapshot?.status.recordingState ?? .stopped) else { throw WorkbenchError.conflict("后台 Agent 仍在录制；请先停止该会话") }
            let parts = screen.split(separator: ":"); let display = parts.first == "display" ? parts.last.flatMap { UInt32($0) } : nil; let window = parts.first == "window" ? parts.last.flatMap { UInt32($0) } : nil
            let request = NativeRecordingRequest(displayID: display, windowID: window, systemAudio: systemAudio && !screen.isEmpty, microphoneDeviceID: microphone.isEmpty ? nil : microphone, cameraDeviceID: camera.isEmpty ? nil : camera, confirmedAt: Date(), resumeSessionID: resume ? captureSnapshot?.activeSessionID : nil)
            let originOwner = account?.accountID, previousSession = foregroundCapture.capture.activeSessionID
            if resume, let id = request.resumeSessionID, let bound = captureOrigins[id]?.accountID, bound != originOwner { throw WorkbenchError.permission("请切回此录制所属账号后继续；仍可停止并保留原件") }
            do { try await foregroundCapture.start(request) }
            catch {
                if !resume, let id = foregroundCapture.capture.activeSessionID, id != previousSession, captureOrigins[id] == nil {
                    captureOrigins[id] = CaptureMaterialOrigin(recordingID: id, accountID: originOwner)
                    try? rememberCaptureOrigin(id, accountID: originOwner)
                }
                await refreshAgent(); throw error
            }
            if !resume, let id = foregroundCapture.capture.activeSessionID {
                do { try rememberCaptureOrigin(id, accountID: originOwner) }
                catch {
                    captureOrigins[id] = CaptureMaterialOrigin(recordingID: id, accountID: originOwner)
                    try? await foregroundCapture.capture.stop(reason: "capture_owner_checkpoint_failed")
                    await refreshAgent(); throw error
                }
            }
            await refreshAgent(); notice = resume ? "录制已继续。" : "录制已开始，切换页面或关闭窗口后仍会继续；退出应用时封存。"
        }
    }
    private func rememberCaptureOrigin(_ id: String, accountID: String?) throws {
        let origin = CaptureMaterialOrigin(recordingID: id, accountID: accountID)
        guard let foregroundCapture else { throw WorkbenchError.unavailable("本机录制宿主不可用") }
        try foregroundCapture.journal.store.put(origin, namespace: "capture-material-origins", key: id)
        captureOrigins[id] = origin
    }
    private func finishForegroundCapture(pause: Bool) async throws {
        guard let foregroundCapture, let id = captureSnapshot?.activeSessionID else { throw WorkbenchError.unavailable("没有活动录制。") }
        do { try await foregroundCapture.stop(id, pause: pause); captureFailure = nil }
        catch { captureFailure = "录制原件已保留；封存或播放文件生成需要检查。"; await refreshAgent(); throw error }
        await refreshAgent()
    }
    func stopRecording(pause: Bool) { perform { [self] in try await finishForegroundCapture(pause: pause) } }
    private func exportCaptureOriginals(_ id: String, to directory: URL) async throws -> NativeRecordingExport {
        guard allRecordings.contains(where: { $0.id == id }) else { throw WorkbenchError.permission("录制不属于当前账号或本机匿名空间") }
        if let foregroundCapture, foregroundCapture.contains(id) { return try await foregroundCapture.exportOriginals(id, to: directory) }
        guard let agent else { throw WorkbenchError.unavailable("原录制的后台 Agent 未连接") }
        return try await agent.exportRecording(id, to: directory)
    }
    private func openCapturePreview(_ id: String) async throws -> JSONValue {
        guard allRecordings.contains(where: { $0.id == id }) else { throw WorkbenchError.permission("录制不属于当前账号或本机匿名空间") }
        guard let foregroundCapture, foregroundCapture.contains(id) else { throw WorkbenchError.unavailable("该历史后台录制请先导出原始副本") }
        let playback = try await foregroundCapture.playback(id)
        guard NSWorkspace.shared.open(playback.url) else { throw WorkbenchError.unavailable("系统播放器未能打开文件；原件仍保留") }
        return .object(["opened": .bool(true), "mimeType": .string(playback.mimeType), "durationSeconds": .number(playback.durationSeconds), "markers": try nativeJSON(playback.markers)])
    }
    func previewRecording(_ id: String) { perform { [self] in _ = try await openCapturePreview(id) } }
    func stopBackgroundRecording() {
        perform { [self] in
            guard let agent, let id = agentSnapshot?.activeSessionID else { throw WorkbenchError.unavailable("没有活动后台录制") }
            try await agent.stop(id); await refreshAgent()
        }
    }
    func loadV42Trust() {
        guard credentialPresent else { error = "请先连接设备。"; return }
        let panel = NSOpenPanel(); panel.title = "选择已审阅的 Vibe42 版本能力矩阵"; panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform { [self] in
            guard let store else { throw WorkbenchError.unavailable("设备状态不可用。") }
            let bytes = try Data(contentsOf: url); guard bytes.count <= 65_536 else { throw WorkbenchError.invalid("Trust matrix size") }
            let trust = try JSONDecoder().decode(V42DesktopTrust.self, from: bytes)
            let policy = try V42ReleasePolicy(version: trust.policy.version, sha256: trust.policy.sha256, allowedCapabilities: trust.policy.allowedCapabilities)
            let connected = try await Vibe42Provider.connect(policy: policy, store: store, linkedV42UserID: trust.linkedV42UserID, verifiedTargetFeatures: trust.verifiedTargetFeatures)
            provider = connected; v42Ready = true; let snapshot = await connected.snapshot
            v42AllowedReports = Set(V42ReadOnlyReport.allCases.filter { snapshot.admits($0.operation, policy: policy) && snapshot.admits(.whoami, policy: policy) })
            v42Status = "已核验 v\(snapshot.version) · SHA-256 \(snapshot.binarySHA256.prefix(12)) · \(snapshot.capabilities.count) 项公开能力。执行时仍核验身份和目标。"
        }
    }
    func linkV42Identity(bindingID: String) {
        perform { [self] in
            try Identifiers.requireUUID7(bindingID)
            guard let provider, let client, let store, let account else { throw WorkbenchError.unavailable("请先连接设备并核验可信矩阵。") }
            let binding = try await client.binding(id: bindingID)
            guard binding.provider == "vibe42" else { throw WorkbenchError.invalid("请选择 Vibe42 执行绑定。") }
            let report = try await provider.verifiedIdentityReport(binding: binding)
            let alert = NSAlert(); alert.messageText = "关联已验证的 Vibe42 身份？"; alert.informativeText = "Vibe42 账号：\(report.object?["account"]?.string ?? "—")\nTeam / Profile：\(binding.team ?? "—") / \(binding.profile ?? "—")\n计算机 / 工作区：\(binding.computer ?? "—") / \(binding.workspace ?? "—")\n\n仅向后端发送身份与版本能力元数据。"; alert.addButton(withTitle: "确认关联"); alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let coordinator = try ExecutionCoordinator(client: client, store: store, providers: ["vibe42": provider], account: account)
            _ = try await coordinator.reportIdentity(provider: provider, binding: binding, priorRevision: nil, key: Identifiers.uuid7())
            notice = "当前设备的 Vibe42 身份已关联。可在工作台创建执行。"
        }
    }
    func readV42Report(_ report: V42ReadOnlyReport, bindingID: String) {
        let clickedAt = Date()
        perform { [self] in
            try Identifiers.requireUUID7(bindingID)
            guard let provider, let client, v42AllowedReports.contains(report) else { throw WorkbenchError.unavailable("先在 Vibe42 完成登录，并在可信矩阵中允许此只读能力及 whoami。应用不会自动登录。") }
            let binding = try await client.binding(id: bindingID)
            guard binding.provider == "vibe42" else { throw WorkbenchError.invalid("请选择 Vibe42 绑定。") }
            let data = try await provider.readReport(report, binding: binding, confirmedAt: clickedAt)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let body = String(decoding: try encoder.encode(data), as: UTF8.self)
            resourceReview = ResourceReview(title: report.title, text: "业务绑定：\(binding.computer ?? "—") / \(binding.workspace ?? "—")\nTeam / Profile：\(binding.team ?? "—") / \(binding.profile ?? "—")\n\n提供方原始 JSON（仅本机内存，不上传或记日志）：\n" + body)
        }
    }
    func requestNotifications() { perform { [self] in let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]); notificationStatus = allowed ? "系统通知已允许" : "系统通知未允许，可在系统设置中调整" } }
    private func notify(key: String, title: String, body: String) {
        guard notificationKeys.insert(key).inserted else { return }
        Task { let center = UNUserNotificationCenter.current(); let settings = await center.notificationSettings(); guard settings.authorizationStatus == .authorized else { return }; let content = UNMutableNotificationContent(); content.title = title; content.body = body; try? await center.add(UNNotificationRequest(identifier: key, content: content, trigger: nil)) }
    }
    func terminate() async { nativeLoginSession.cancel(); do { try await foregroundCapture?.shutdown() } catch { self.error = safeFailure(error) }; poller?.cancel(); cloudSyncTask?.cancel(); await chatAdapter.deactivate(); for pane in terminals { await pane.close() }; for coordinator in coordinators.values { await coordinator.deactivate() } }
}

private func requireCoordinator(_ value: ExecutionCoordinator?) throws -> ExecutionCoordinator { guard let value else { throw WorkbenchError.unavailable("Execution coordinator") }; return value }
