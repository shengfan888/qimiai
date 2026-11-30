import AppKit
import SwiftUI
import WorkbenchCore

/// Local windows share native lifetime owners, never a remote execution bridge.
@MainActor final class AgentWindow: NSWindowController {
    let surface: LocalWorkbenchSurface
    init(handler: @escaping (NativeAgentBridgeRequest) async throws -> JSONValue, workbenchHandler: @escaping (WorkbenchBridgeRequest) async throws -> JSONValue, intentHandler: @escaping (ExecutionIntent) -> Void) {
        surface = LocalWorkbenchSurface()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Agent · FDE Workbench"; window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WebSurface(webView: surface.webView))
        surface.onIntent = intentHandler; surface.onAgentRequest = handler; surface.onWorkbenchRequest = workbenchHandler
        surface.reload(fragment: "/agents")
        window.center(); showWindow(nil)
    }
    required init?(coder: NSCoder) { nil }
}
