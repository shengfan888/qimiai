import Foundation
import AppKit
import WebKit
import WorkbenchCore

/// Opt-in developer acceptance harness. It uses synthetic bytes and a disposable
/// loopback HTTP fixture, never Keychain, TCC, SMAppService or external accounts.
@MainActor enum DesktopSmoke {
    static var started = false
    static func runIfRequested(model: DesktopModel) async {
        let args = CommandLine.arguments
        guard model.configuration.development, !started, let index = args.firstIndex(of: "--ui-smoke"), args.count > index + 3,
              args[index + 2] == "--fixture-origin", let origin = URL(string: args[index + 3]), ["127.0.0.1", "localhost"].contains(origin.host ?? "") else { return }
        started = true
        let report = URL(fileURLWithPath: args[index + 1])
        guard report.path.hasPrefix("/tmp/") || report.path.hasPrefix(FileManager.default.temporaryDirectory.path) || report.path.hasPrefix("/private/tmp/") else { return }
        var results: [String: Any] = [:]
        do {
            var fixtureConfig = model.configuration
            fixtureConfig.tokenEnvironment = "FDE_SYNTHETIC_UNUSED"
            fixtureConfig.developmentStateDirectory = nil
            do { try fixtureConfig.validate(); results["developer_credentials_require_isolated_state"] = false }
            catch { results["developer_credentials_require_isolated_state"] = true }
            fixtureConfig.developmentStateDirectory = report.deletingLastPathComponent().appendingPathComponent("isolated-state")
            try fixtureConfig.validate()
            try await until { !model.workbench.loading }
            guard model.workbench.failure == nil else { throw WorkbenchError.unavailable("Bundled workbench unavailable") }
            let local = try await model.workbench.webView.callAsyncJavaScript("""
                const ids = requestIDs;
                const invoke = (op, fields = {}) => new Promise((resolve, reject) => {
                  const id = ids.shift(); const timer = setTimeout(() => { window.removeEventListener('fde-workbench-response', listener); reject(new Error('bridge_timeout')); }, 5000);
                  const listener = (event) => { if (event.detail.id !== id) return; clearTimeout(timer); window.removeEventListener('fde-workbench-response', listener); event.detail.ok ? resolve(event.detail.result) : reject(new Error(event.detail.error)); };
                  window.addEventListener('fde-workbench-response', listener); window.webkit.messageHandlers.workbench.postMessage({id, op, ...fields});
                });
                const initial = await invoke('bootstrap');
                const material = await invoke('materialSave', {expectedActorID:initial.actor.id, title:'Synthetic offline note', text:'Durable local fixture'});
                const read = await invoke('materialRead', {expectedActorID:initial.actor.id, materialID:material.id});
                const list = await invoke('materialsList', {expectedActorID:initial.actor.id});
                return {localScheme:location.protocol === 'fde-workbench:', offline:!initial.cloudConnected,
                  durable:read.text === 'Durable local fixture' && list.items.some(item => item.id === material.id),
                  nativeAgent:typeof window.webkit?.messageHandlers?.agentSession !== 'undefined',
                  noToken:Object.keys(initial).sort().join(',') === 'actor,backendOrigin,cloudConnected,webOrigin' && Object.keys(initial.actor).sort().join(',') === 'display_name,id,is_admin,kind', title:document.title};
                """, arguments: ["requestIDs": (0..<4).map { _ in UUID().uuidString }], in: nil, contentWorld: .page) as? [String: Any]
            results["bundled_local_origin_loaded"] = local?["localScheme"] as? Bool == true
            results["offline_native_material_save_read"] = local?["offline"] as? Bool == true && local?["durable"] as? Bool == true
            results["local_agent_bridge_without_cloud_login"] = local?["nativeAgent"] as? Bool == true
            results["bootstrap_has_no_native_credential"] = local?["noToken"] as? Bool == true
            let snapshot: NSImage = try await withCheckedThrowingContinuation { continuation in
                model.workbench.webView.takeSnapshot(with: nil) { image, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let image { continuation.resume(returning: image) }
                    else { continuation.resume(throwing: WorkbenchError.unavailable("Bundled view snapshot unavailable")) }
                }
            }
            guard let tiff = snapshot.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) else { throw WorkbenchError.unavailable("Bundled view snapshot unavailable") }
            try png.write(to: report.deletingLastPathComponent().appendingPathComponent("bundled-workbench.png"), options: .atomic)
            results["bundled_webview_snapshot_written"] = true
            let clipboardVersion = NSPasteboard.general.changeCount
            let command = "printf '\\033[31mFDE_TERMINAL_SMOKE\\033[0m\\n'; printf '\\033]52;c;YmxvY2tlZA==\\007'; IFS= read -r value; printf '\\nINPUT:%s\\n' \"$value\"; stty size; sleep 1"
            let session = try TerminalSession(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command], directory: FileManager.default.temporaryDirectory)
            let pane = TerminalPane(title: "合成终端验收", detail: "一次性本地 shell · 无外部账号", session: session)
            model.addTerminal(pane)
            try await until { pane.ready }
            model.page = .settings; try await Task.sleep(for: .milliseconds(200))
            model.page = .terminal; try await Task.sleep(for: .milliseconds(200))
            results["hidden_terminal_resize_preserves_session"] = pane.failure == nil
            _ = try await pane.webView.callAsyncJavaScript("window.webkit.messageHandlers.terminal.postMessage({kind:'input', value:'中文输入 ✓\\n'});", arguments: [:], in: nil, contentWorld: .page)
            try await until { pane.state.contains("结束") || pane.failure != nil }
            guard pane.failure == nil else { throw WorkbenchError.unavailable(pane.failure!) }
            guard let rendered = try await pane.webView.callAsyncJavaScript("return window.fdeTerminal.inspect();", arguments: [:], in: nil, contentWorld: .page) as? [String: Any], let content = rendered["text"] as? String else { throw WorkbenchError.invalid("Terminal renderer inspect") }
            results["terminal_utf8_and_ansi"] = content.contains("FDE_TERMINAL_SMOKE") && content.contains("INPUT:中文输入 ✓") && !content.contains("\u{1b}")
            let rows = rendered["rows"] as? Int ?? 0, columns = rendered["columns"] as? Int ?? 0
            results["pty_resize_roundtrip"] = rows > 2 && columns > 2 && content.contains("\(rows) \(columns)")
            results["osc52_clipboard_unchanged"] = NSPasteboard.general.changeCount == clipboardVersion
            results["terminal_has_no_execution_bridge"] = try await pane.webView.callAsyncJavaScript("return typeof window.webkit?.messageHandlers?.executionIntent === 'undefined';", arguments: [:], in: nil, contentWorld: .page) as? Bool == true
            let web = WorkbenchWebSurface(policy: try DesktopOriginPolicy(origin: origin, development: true))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = web.webView // real WebKit view, kept separate from the app terminal
            try await until { !web.loading }
            guard web.failure == nil else { throw WorkbenchError.unavailable("Fixture page unavailable") }
            results["cloud_management_has_no_native_execution_bridge"] = try await web.webView.callAsyncJavaScript("return typeof window.webkit?.messageHandlers?.executionIntent === 'undefined' && typeof window.webkit?.messageHandlers?.agentSession === 'undefined' && typeof window.webkit?.messageHandlers?.workbench === 'undefined';", arguments: [:], in: nil, contentWorld: .page) as? Bool == true
            results["business_has_no_terminal_bridge"] = try await web.webView.callAsyncJavaScript("return typeof window.webkit?.messageHandlers?.terminal === 'undefined';", arguments: [:], in: nil, contentWorld: .page) as? Bool == true
            _ = try await web.webView.callAsyncJavaScript("window.fetch = async () => { throw new Error('page_fetch_must_not_read_handoff'); };", arguments: [:], in: nil, contentWorld: .page)
            let credential = try DeviceCredential(accountID: Identifiers.uuid7(), deviceID: Identifiers.uuid7(), token: "synthetic-device-only", expiresAt: Date().addingTimeInterval(60))
            let client = try BackendClient(baseURL: origin, allowLoopbackHTTP: true, transport: { request in
                guard request.url?.path == "/v1/auth/handoffs", request.value(forHTTPHeaderField: "Idempotency-Key") != nil,
                      let data = request.httpBody, let json = try JSONSerialization.jsonObject(with: data) as? [String: String], let challenge = json["challenge"] else { throw WorkbenchError.invalid("Synthetic handoff contract") }
                let payload = try JSONSerialization.data(withJSONObject: ["code": challenge, "expires_at": "2026-11-30T00:00:00Z"])
                return (payload, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }, credential: { credential })
            try await web.login(client: client)
            try await until { !web.loading }
            let body = try await web.webView.callAsyncJavaScript("return document.body.textContent;", arguments: [:], in: nil, contentWorld: .page) as? String ?? ""
            let cookies = await web.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            results["isolated_pkce_handoff_http_only_cookie"] = body.contains("SYNTHETIC_AUTHENTICATED") && cookies.contains { $0.name == "fde_smoke" && $0.isHTTPOnly }
            results["terminal_cookie_store_isolated"] = await pane.webView.configuration.websiteDataStore.httpCookieStore.allCookies().isEmpty
            await pane.close(); window.close()
            results["passed"] = results.values.allSatisfy { ($0 as? Bool) == true }
        } catch { results["passed"] = false; results["failure"] = safeFailure(error); results["failure_domain"] = (error as NSError).domain; results["failure_code"] = (error as NSError).code }
        do { try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic) }
        catch { model.error = "合成验收报告无法保存。" }
        model.notice = (results["passed"] as? Bool == true) ? "合成 PTY、WebKit 边界与登录交接检查通过。" : "合成检查未通过，请查看指定报告。"
    }
    private static func until(_ predicate: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<200 { if predicate() { return }; try await Task.sleep(for: .milliseconds(50)) }
        throw WorkbenchError.unavailable("Synthetic UI condition timed out")
    }
}
