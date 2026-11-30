import AppKit
import SwiftUI
import WebKit
import WorkbenchCore

struct WebSurface: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

@MainActor final class WorkbenchWebSurface: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let policy: DesktopOriginPolicy
    let webView: WKWebView
    @Published var loading = true
    @Published var failure: String?
    var onReady: (() -> Void)?
    private var loginInFlight = false
    init(policy: DesktopOriginPolicy) {
        self.policy = policy
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.userContentController = WKUserContentController()
        // UI mode survives same-origin OIDC redirects; this grants no authorization.
        config.userContentController.addUserScript(WKUserScript(source: "window.__FDE_DESKTOP_MANAGEMENT__ = true; try { sessionStorage.setItem('fde.desktopManagement', '1'); } catch {}", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self; webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        reload()
    }
    func reload() { failure = nil; loading = true; var url = URLComponents(url: policy.origin, resolvingAgainstBaseURL: false)!; url.queryItems = [URLQueryItem(name: "desktop_management", value: "1")]; url.fragment = "/management"; webView.load(URLRequest(url: url.url!)) }
    func clearSession() async {
        await webView.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        reload()
    }
    func login(client: BackendClient) async throws {
        guard !loginInFlight, let current = webView.url, policy.allows(current), !loading else { throw WorkbenchError.unavailable("请先等待工作台页面加载完成。") }
        loginInFlight = true; defer { loginInFlight = false }
        let proof = try LoginHandoffProof()
        let result = try await client.request(JSONValue.self, method: "POST", path: ["auth", "handoffs"], body: .object(["challenge": .string(proof.challenge)]), idempotencyKey: Identifiers.uuid7()).value
        guard let code = result.object?["code"]?.string else { throw WorkbenchError.invalid("Handoff response") }
        // Isolated JS world protects the verifier from page-global hooks. Arguments
        // never become URL parameters, localStorage, DOM, log output or page events.
        let outcome = try await webView.callAsyncJavaScript("""
            if (location.origin !== origin) throw new Error('origin_changed');
            const response = await fetch('/v1/auth/handoffs/exchange', {method: 'POST', credentials: 'same-origin', redirect: 'error', headers: {'Content-Type': 'application/json', 'Idempotency-Key': key}, body: JSON.stringify({code, verifier})});
            return response.status;
            """, arguments: ["origin": policy.serializedOrigin, "code": code, "verifier": proof.verifier, "key": Identifiers.uuid7()], in: nil, contentWorld: WKContentWorld.world(name: "FDE.NativeLogin"))
        guard let status = outcome as? Int, (200..<300).contains(status) else { throw WorkbenchError.unavailable("一次性交接未完成。请检查同源 /v1 代理和设备状态后重新登录。") }
        reload()
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if policy.allows(url) { decisionHandler(.allow); return }
        decisionHandler(.cancel)
        if navigationAction.navigationType == .linkActivated { openExternalLink(url) }
        else { failure = "页面尝试前往未获准地址。请使用系统浏览器完成外部登录。" }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url { openExternalLink(url) }; return nil
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false; failure = nil; onReady?() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loading = false; failure = "工作台暂时无法连接。确认服务已启动，再点击重新加载。" }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loading = false; failure = "工作台加载中断，请重新加载。" }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loading = false; failure = "工作台页面进程已退出，请重新加载。" }
    private func openExternalLink(_ url: URL) {
        guard let safe = try? TerminalBoundary.link(url.absoluteString) else { failure = "已阻止不受支持的外部链接。"; return }
        let alert = NSAlert(); alert.messageText = "在系统浏览器打开链接？"; alert.informativeText = safe.absoluteString
        alert.addButton(withTitle: "打开浏览器"); alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(safe) }
    }
}

final class TerminalResourceHandler: NSObject, WKURLSchemeHandler {
    private let resources = Set(["index.html", "terminal.js", "terminal.tokens.css", "terminal.css", "xterm.js", "xterm.css", "addon-fit.js", "addon-web-links.js"])
    private let resourceBundle: Bundle = {
        // Keep resources inside Contents/Resources in distributable .app bundles.
        // SwiftPM's generated accessor alone would look at the app bundle root.
        if let resources = Bundle.main.resourceURL,
           let bundle = Bundle(url: resources.appendingPathComponent("FDEWorkbenchCore_WorkbenchDesktop.bundle")) { return bundle }
        return Bundle.module
    }()
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.scheme == "fde-terminal", url.host == "local", url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil, url.port == nil, url.path == "/" + url.lastPathComponent, resources.contains(url.lastPathComponent),
              let file = resourceBundle.url(forResource: url.lastPathComponent, withExtension: nil, subdirectory: "Terminal"), let data = try? Data(contentsOf: file) else { urlSchemeTask.didFailWithError(WorkbenchError.permission("Terminal resource denied")); return }
        let mime = url.pathExtension == "js" ? "application/javascript" : (url.pathExtension == "css" ? "text/css" : "text/html")
        urlSchemeTask.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: "utf-8")); urlSchemeTask.didReceive(data); urlSchemeTask.didFinish()
    }
    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

@MainActor final class TerminalPane: NSObject, ObservableObject, Identifiable, WKScriptMessageHandler, WKNavigationDelegate {
    let id = UUID()
    @Published var title: String
    let detail: String
    let runID: String?
    let webView: WKWebView
    let session: TerminalSession?
    let conversationID: String
    let catalog: ConversationCatalog?
    let coordinator: ExecutionCoordinator?
    let executionProvider: String?
    @Published var state = "正在连接"
    @Published var ready = false
    @Published var failure: String?
    private var reader: Task<Void, Never>?
    private var closed = false
    @Published private(set) var live: Bool
    private var transcript: Data
    private var saveTask: Task<Void, Never>?
    var onHistoryChange: (() -> Void)?
    private let resources = TerminalResourceHandler()
    init(title: String, detail: String, session: TerminalSession?, runID: String? = nil, coordinator: ExecutionCoordinator? = nil, executionProvider: String? = nil, conversationID: String = Identifiers.uuid7(), catalog: ConversationCatalog? = nil) {
        self.title = title; self.detail = detail; self.session = session; self.runID = runID; self.coordinator = coordinator
        self.executionProvider = executionProvider
        self.conversationID = conversationID; self.catalog = catalog; live = session != nil
        transcript = (try? catalog?.transcript(conversationID)) ?? Data()
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent(); config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(resources, forURLScheme: "fde-terminal")
        config.userContentController = WKUserContentController(); webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "terminal"); webView.navigationDelegate = self
        webView.load(URLRequest(url: URL(string: "fde-terminal://local/index.html")!))
        if session != nil { read() } else { state = "历史记录 · 未运行" }
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === webView, message.name == "terminal", message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.scheme == "fde-terminal", message.frameInfo.request.url?.host == "local",
              let body = message.body as? [String: Any], let kind = body["kind"] as? String, !closed else { return }
        do {
            switch kind {
            case "ready":
                guard !ready else { return }; ready = true
                if live { state = "已连接" }
                let history = transcript
                Task { [weak self] in guard let self else { return }; do { try await render(history) } catch { self.failure = safeFailure(error) } }
            case "input":
                guard live, let value = body["value"] as? String, value.utf8.count <= 65_536 else { return }; try session?.write(Data(value.utf8))
            case "binary": guard live, let value = body["value"] as? String else { return }; try session?.write(TerminalBoundary.binary(value))
            case "resize":
                guard let columns = body["columns"] as? Int, let rows = body["rows"] as? Int else { return }
                let size = try TerminalBoundary.resize(columns: columns, rows: rows); if live { try session?.resize(columns: size.0, rows: size.1) }
            case "copy": if let value = body["value"] as? String { copy(value) }
            case "paste": paste()
            case "link": if let value = body["value"] as? String { try openLink(value) }
            default: throw WorkbenchError.invalid("Terminal message not permitted")
            }
        } catch { failure = safeFailure(error) }
    }
    private func read() {
        reader = Task { [weak self] in
            guard let self, let session else { return }
            do {
                for try await bytes in session.bytes {
                    try Task.checkCancellation()
                    transcript.append(bytes)
                    if transcript.count > ConversationCatalog.transcriptLimit { transcript = Data(transcript.suffix(ConversationCatalog.transcriptLimit)) }
                    scheduleSave()
                    // A hidden or crashed WebView is not the lifetime owner of PTY.
                    // Keep draining bytes and saving history even while it is absent.
                    if ready { do { try await render(bytes) } catch { ready = false; failure = "终端视图需要重新加载，进程仍保留。" } }
                }
                if !closed { live = false; state = "进程已结束 · 历史保留"; saveHistory(state: .stopped) }
            } catch { if !closed { live = false; state = "连接中断"; failure = safeFailure(error); saveHistory(state: .interrupted) } }
        }
    }
    private func render(_ bytes: Data) async throws {
        guard !bytes.isEmpty else { return }
        _ = try await webView.callAsyncJavaScript("return await window.fdeTerminal.write(data);", arguments: ["data": bytes.base64EncodedString()], in: nil, contentWorld: .page)
    }
    private func scheduleSave() {
        guard catalog != nil, saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            saveTask = nil; saveHistory()
        }
    }
    func saveHistory(state: ConversationState? = nil) {
        guard let catalog else { return }
        do {
            try catalog.saveTranscript(transcript, id: conversationID)
            if let state, var record = try catalog.record(conversationID) { record.state = state; try catalog.save(record); onHistoryChange?() }
        } catch { failure = "会话历史保存失败：" + safeFailure(error) }
    }
    func reloadView() { ready = false; failure = nil; webView.load(URLRequest(url: URL(string: "fde-terminal://local/index.html")!)) }
    func copySelection() { Task { if let text = try? await webView.callAsyncJavaScript("return window.fdeTerminal.selection();", arguments: [:], in: nil, contentWorld: .page) as? String { copy(text) } } }
    private func copy(_ text: String) {
        guard !text.isEmpty, text.utf8.count <= 1_048_576 else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
    func paste() {
        guard ready, live, !closed, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        guard text.utf8.count <= 65_536 else { failure = "粘贴内容超过 64 KB，请缩短后重试。"; return }
        if text.contains("\n") || text.contains("\r") || text.contains("\u{1b}") {
            let alert = NSAlert(); alert.messageText = "确认粘贴到当前终端"; alert.informativeText = "内容包含换行或控制字符，可能立即执行命令。\n\n" + String(text.prefix(1200)); alert.addButton(withTitle: "粘贴内容"); alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task { do { _ = try await webView.callAsyncJavaScript("window.fdeTerminal.paste(value);", arguments: ["value": text], in: nil, contentWorld: .page) } catch { failure = safeFailure(error) } }
    }
    private func openLink(_ value: String) throws {
        let url = try TerminalBoundary.link(value)
        let alert = NSAlert(); alert.messageText = "打开终端中的链接？"; alert.informativeText = url.absoluteString
        alert.addButton(withTitle: "打开浏览器"); alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
    }
    func close(interrupted: Bool = false) async {
        guard !closed else { return }; closed = true; live = false; state = interrupted ? "已中断 · 历史保留" : "已停止 · 历史保留"; saveTask?.cancel(); saveTask = nil
        saveHistory(state: interrupted ? .interrupted : .stopped)
        reader?.cancel(); session?.detach()
        if let runID, let coordinator { do { try await coordinator.detachTerminal(runID: runID) } catch { failure = safeFailure(error) } }
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url
        decisionHandler(url?.absoluteString == "fde-terminal://local/index.html" ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failure = "本地终端资源未加载。请重新构建包含资源的 .app。"; state = "无法连接" }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failure = "终端视图进程退出。CLI 继续运行，可重新加载视图。"; ready = false; state = "视图中断 · 进程保留"; saveHistory() }
}
