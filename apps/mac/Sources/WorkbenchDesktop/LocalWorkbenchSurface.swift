import AppKit
import WebKit
import WorkbenchCore
import UniformTypeIdentifiers

private final class WorkbenchResourceHandler: NSObject, WKURLSchemeHandler {
    private var bundle: Bundle {
        if let root = Bundle.main.resourceURL, let bundle = Bundle(url: root.appendingPathComponent("FDEWorkbenchCore_WorkbenchDesktop.bundle")) { return bundle }
        return Bundle.module
    }
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        do {
            guard let url = task.request.url, task.request.httpMethod == "GET" || task.request.httpMethod == nil else { throw WorkbenchError.permission("Local resource denied") }
            let path = try LocalWorkbenchOrigin.resourcePath(url)
            guard let root = bundle.resourceURL?.appendingPathComponent("Workbench", isDirectory: true) else { throw WorkbenchError.unavailable("本地工作台资源未打包") }
            let file = root.appendingPathComponent(path).resolvingSymlinksInPath()
            guard file.path.hasPrefix(root.resolvingSymlinksInPath().path + "/"), try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw WorkbenchError.permission("Local resource denied") }
            let data = try Data(contentsOf: file)
            guard data.count <= 32 * 1024 * 1024 else { throw WorkbenchError.invalid("Local resource limit") }
            let mime = ["js", "mjs"].contains(file.pathExtension) ? "application/javascript" : UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: "utf-8")); task.didReceive(data); task.didFinish()
        } catch { task.didFailWithError(error) }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// The only business surface with native authority is shipped inside this application.
@MainActor final class LocalWorkbenchSurface: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    let webView: WKWebView
    @Published var loading = true
    @Published var failure: String?
    var onIntent: ((ExecutionIntent) -> Void)?
    var onAgentRequest: ((NativeAgentBridgeRequest) async throws -> JSONValue)?
    var onWorkbenchRequest: ((WorkbenchBridgeRequest) async throws -> JSONValue)?
    private let resources = WorkbenchResourceHandler()
    private var generation = 0
    init(nativeCaptureBar: Bool = false) {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.setURLSchemeHandler(resources, forURLScheme: "fde-workbench")
        config.userContentController = WKUserContentController()
        if nativeCaptureBar { config.userContentController.addUserScript(WKUserScript(source: "window.__FDE_NATIVE_CAPTURE_BAR__ = true;", injectionTime: .atDocumentStart, forMainFrameOnly: true)) }
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "executionIntent")
        config.userContentController.add(self, name: "agentSession")
        config.userContentController.add(self, name: "workbench")
        webView.navigationDelegate = self
        reload()
    }
    func publishIdentity(_ actor: JSONValue) async {
        guard let current = webView.url, LocalWorkbenchOrigin.allows(current),
              let value = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(actor)) else { return }
        _ = try? await webView.callAsyncJavaScript("window.dispatchEvent(new CustomEvent('fde-workbench-identity',{detail:actor}));", arguments: ["actor": value], in: nil, contentWorld: .page)
    }
    func reload(fragment: String? = nil) {
        generation += 1; failure = nil; loading = true
        var url = URLComponents(url: LocalWorkbenchOrigin.url, resolvingAgainstBaseURL: false)!; url.fragment = fragment
        webView.load(URLRequest(url: url.url!))
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === webView, message.frameInfo.isMainFrame,
              let source = message.frameInfo.request.url, LocalWorkbenchOrigin.allows(source),
              let current = webView.url, LocalWorkbenchOrigin.allows(current),
              message.frameInfo.securityOrigin.protocol == "fde-workbench", message.frameInfo.securityOrigin.host == "local" else { return }
        if message.name == "executionIntent" {
            do { onIntent?(try LocalWorkbenchOrigin.executionMessage(message.body, source: source, topFrame: message.frameInfo.isMainFrame)) }
            catch { failure = "已拒绝不符合约定的本地执行意图" }
            return
        }
        let epoch = generation
        guard let object = message.body as? [String: Any], let id = object["id"] as? String, UUID(uuidString: id) != nil else { return }
        let channel = message.name
        Task {
            var reply: [String: Any] = ["id": id]
            do {
                let result: JSONValue
                if channel == "agentSession", let handler = onAgentRequest { result = try await handler(NativeAgentBridgeRequest.decode(object)) }
                else if channel == "workbench", let handler = onWorkbenchRequest { result = try await handler(WorkbenchBridgeRequest.decode(object)) }
                else { throw WorkbenchError.unavailable("本地工作台尚未就绪") }
                reply["ok"] = true; reply["result"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result), options: [.fragmentsAllowed])
            } catch { reply["ok"] = false; reply["error"] = safeFailure(error) }
            guard generation == epoch, let current = webView.url, LocalWorkbenchOrigin.allows(current) else { return }
            let event = channel == "agentSession" ? "fde-agent-response" : "fde-workbench-response"
            _ = try? await webView.callAsyncJavaScript("window.dispatchEvent(new CustomEvent(event, {detail:reply}));", arguments: ["event": event, "reply": reply], in: nil, contentWorld: .page)
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.request.url.map(LocalWorkbenchOrigin.allows) == true ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false; failure = nil }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loading = false; failure = "本地工作台资源未加载。请先构建桌面前端资源并重新打包。" }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loading = false; failure = "本地工作台加载中断，请重新加载。" }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { generation += 1; loading = false; failure = "本地工作台视图已退出；本机任务仍由原生进程保留。" }
}
