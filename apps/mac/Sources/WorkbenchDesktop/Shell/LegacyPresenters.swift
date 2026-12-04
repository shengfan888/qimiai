import AppKit
import WorkbenchCore

/// B0 preserves the existing dialogs. The shell may replace their presentation independently.
@MainActor final class LegacyAgentPresenter: AgentSessionPresenter {
    private var browsers: [PreviewBrowser] = []
    func chooseWorkspace() throws -> URL? {
        let panel = NSOpenPanel(); panel.title = "选择 Agent 工作区"; panel.prompt = "选择工作区"; panel.canChooseDirectories = true; panel.canChooseFiles = false
        return panel.runModal() == .OK ? panel.url : nil
    }
    func chooseFiles() throws -> [URL]? {
        let panel = NSOpenPanel(); panel.title = "添加到会话"; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls : nil
    }
    func openBrowser(_ url: URL) throws {
        browsers.removeAll { $0.window?.isVisible != true }
        guard browsers.count < 12 else { throw WorkbenchError.unavailable("请先关闭一个网页预览窗口") }
        browsers.append(PreviewBrowser(url: url))
    }
    func closeBrowsers() { for browser in browsers { browser.close() }; browsers.removeAll() }
    func confirm(_ options: LocalCLIOptions, workspace: String) throws {
        let alert = NSAlert(); alert.messageText = "使用 \(options.tool.title) 开始会话？"
        alert.informativeText = "工作区：\(workspace)\n模型：\(options.model.isEmpty ? "CLI 默认" : options.model) · 强度：\(options.effort.isEmpty ? "沿用 CLI 配置" : options.effort)\n\n" + (options.fullAccess ? "完全访问：CLI 将以当前 Mac 用户权限执行命令和修改文件。此选项仅作用于这个本机会话。" : "受限模式：Codex 只读；Claude 遵循本机已有工具规则，遇到需要确认的操作直接拒绝。")
        alert.addButton(withTitle: "使用此配置"); alert.addButton(withTitle: "取消")
        if options.tool == .piagent { alert.informativeText = "工作区：\(workspace)\n模型：\(options.model.isEmpty ? "Pi 默认" : options.model) · 强度：\(options.effort.isEmpty ? "沿用 CLI 配置" : options.effort)\n\nPi 沿用自身的工具权限；工作台不提供额外沙箱或权限开关。职能预设只影响任务说明。" }
        if options.tool == .dsh { alert.informativeText = "工作区：\(workspace)\nDSH 沿用本机配置与工具规则。" + (options.fullAccess ? "对 ACP 发出的确认请求自动选择仅本次允许。" : "对 ACP 发出的确认请求逐次询问。") + "这不会额外创建系统沙箱。" }
        guard alert.runModal() == .alertFirstButtonReturn else { throw WorkbenchError.invalid("已取消会话配置") }
    }
    func permission(_ request: DSHACPPermissionRequest) -> String? {
        let alert = NSAlert(); alert.messageText = "DSH 请求执行工具"; alert.informativeText = request.title
        alert.addButton(withTitle: "仅本次允许"); alert.addButton(withTitle: "拒绝")
        let allowed = alert.runModal() == .alertFirstButtonReturn
        return request.options.first { $0.kind == (allowed ? "allow_once" : "reject_once") }?.id
    }
}

@MainActor final class LegacyWorkbenchPresenter: WorkbenchPresenter {
    func chooseUpload(newAsset: Bool, audience: String) throws -> URL? {
        let panel = NSOpenPanel(); panel.title = newAsset ? "上传项目资料" : "上传新的固定版本"; panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = false
        panel.message = audience == "internal" ? "此资料将按你选择的项目内部权限上传。" : "此资料以本人私有范围上传。"
        return panel.runModal() == .OK ? panel.url : nil
    }
    func chooseExport(versionID: String) throws -> URL? {
        let panel = NSSavePanel(); panel.title = "下载资料到本机"; panel.nameFieldStringValue = "asset-" + versionID
        return panel.runModal() == .OK ? panel.url : nil
    }
    func chooseImport() throws -> [URL]? {
        let panel = NSOpenPanel(); panel.title = "导入本地资料"; panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls : nil
    }
    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}
