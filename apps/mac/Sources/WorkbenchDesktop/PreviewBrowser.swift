import AppKit
import SwiftUI
import WebKit
import WorkbenchCore

/// A separate browsing surface: no native execution handlers, no workbench cookies.
@MainActor final class PreviewBrowser: NSWindowController, WKNavigationDelegate, WKUIDelegate {
    let browser: WKWebView
    init(url: URL) {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        browser = WKWebView(frame: .zero, configuration: config)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1050, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "网页预览 · " + (url.host ?? "")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PreviewBrowserView(browser: browser, initialURL: url.absoluteString))
        browser.navigationDelegate = self; browser.uiDelegate = self
        browser.load(URLRequest(url: url)); window.center(); showWindow(nil)
    }
    required init?(coder: NSCoder) { nil }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, (try? TerminalBoundary.link(url.absoluteString)) != nil else { decisionHandler(.cancel); return }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.navigationType == .linkActivated, let url = action.request.url, (try? TerminalBoundary.link(url.absoluteString)) != nil { browser.load(URLRequest(url: url)) }
        return nil
    }
}
private struct PreviewBrowserView: View {
    let browser: WKWebView
    @State var address: String
    init(browser: WKWebView, initialURL: String) { self.browser = browser; _address = State(initialValue: initialURL) }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { browser.goBack() } label: { Image(systemName: "chevron.left") }.help("后退")
                Button { browser.goForward() } label: { Image(systemName: "chevron.right") }.help("前进")
                Button { browser.reload() } label: { Image(systemName: "arrow.clockwise") }.help("刷新")
                TextField("网页地址", text: $address).textFieldStyle(.roundedBorder).onSubmit(open)
                Button("打开", action: open)
                Button("系统浏览器") { if let url = browser.url { NSWorkspace.shared.open(url) } }
            }.padding(10)
            Divider(); WebSurface(webView: browser)
        }
    }
    private func open() { if let url = try? TerminalBoundary.link(address) { browser.load(URLRequest(url: url)) } }
}
