import SwiftUI
import AppKit
import ServiceManagement

@MainActor final class DesktopDelegate: NSObject, NSApplicationDelegate {
    weak var model: DesktopModel?
    func applicationDidFinishLaunching(_ notification: Notification) { NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if !model.terminals.isEmpty {
            let alert = NSAlert(); alert.messageText = "退出 FDE Workbench？"; alert.informativeText = "本机终端连接会关闭，前台录制会先停止并封存。已启用的后台 Agent 继续同步。"; alert.addButton(withTitle: "退出应用"); alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        Task { await model.terminate(); sender.reply(toApplicationShouldTerminate: true) }; return .terminateLater
    }
}
@main struct WorkbenchDesktopApp: App {
    @NSApplicationDelegateAdaptor(DesktopDelegate.self) var delegate
    @StateObject private var model = DesktopModel()
    @Environment(\.openWindow) private var openWindow
    var body: some Scene {
        Window("FDE Workbench", id: "workbench") {
            DesktopRootView(model: model)
                .onAppear { delegate.model = model; model.bringWorkbenchToFront = { openWindow(id: "workbench"); NSApp.activate(ignoringOtherApps: true) }; Task { await DesktopSmoke.runIfRequested(model: model) } }
                .onOpenURL { model.receive(url: $0) }
        }.defaultSize(width: 1220, height: 820)
            .commands {
                CommandGroup(after: .newItem) {
                    Button("开始/继续录音") { model.quickStartCapture(mode: "audio") }.keyboardShortcut("r", modifiers: [.command, .option])
                    Button("开始/继续录屏") { model.quickStartCapture(mode: "screen") }.keyboardShortcut("s", modifiers: [.command, .option])
                    Button("随手记") { model.openQuickCapture("note") }.keyboardShortcut("n", modifiers: [.command, .option])
                    Divider()
                    Button("打开本地终端…") { model.openLocalTerminal() }.keyboardShortcut("t", modifiers: .command)
                    Button("显示工作台") { model.page = .workbench; openWindow(id: "workbench"); NSApp.activate(ignoringOtherApps: true) }.keyboardShortcut("1", modifiers: .command)
                }
                CommandGroup(after: .newItem) { Button("新 Agent 窗口") { do { try model.openAgentWindow() } catch { model.error = safeFailure(error) } }.keyboardShortcut("n", modifiers: [.command, .shift]) }
                CommandGroup(replacing: .appSettings) { Button("设置…") { model.page = .settings; if model.captureSnapshot != nil { model.loadCaptureSources() }; openWindow(id: "workbench"); NSApp.activate(ignoringOtherApps: true) }.keyboardShortcut(",", modifiers: .command) }
            }
        MenuBarExtra("FDE Workbench", systemImage: model.captureSnapshot?.status.recordingState == .recording ? "record.circle.fill" : "square.stack.3d.up") {
            Text(model.deviceLabel)
            Divider()
            Button("录音 (⌥⌘R)") { model.quickStartCapture(mode: "audio"); openWindow(id: "workbench"); NSApp.activate(ignoringOtherApps: true) }
            Button("录屏 (⌥⌘S)") { model.quickStartCapture(mode: "screen"); openWindow(id: "workbench"); NSApp.activate(ignoringOtherApps: true) }
            Button("随手记 (⌥⌘N)") { model.openQuickCapture("note"); openWindow(id: "workbench"); NSApp.activate(ignoringOtherApps: true) }
            Divider()
            Button("打开工作台") { model.page = .workbench; openWindow(id: "workbench"); NSApp.activate(ignoringOtherApps: true) }
            Button("设置与录制源") { model.page = .settings; if model.captureSnapshot != nil { model.loadCaptureSources() }; openWindow(id: "workbench"); NSApp.activate(ignoringOtherApps: true) }
            if model.captureSnapshot?.status.recordingState == .recording { Button("停止录制") { model.stopRecording(pause: false) } }
            Divider()
            Button("退出 FDE Workbench") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
    }
}
