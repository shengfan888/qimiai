import SwiftUI
import AppKit
import ServiceManagement
import WorkbenchCore

extension V42ReadOnlyReport {
    var title: String {
        switch self { case .resources: return "资源清单"; case .team: return "Team 与当前角色"; case .members: return "Team 成员"; case .usage: return "本期用量"; case .deviceUsage: return "设备用量" }
    }
}

private let accent = Color(red: 0.145, green: 0.388, blue: 0.922)
struct DesktopRootView: View {
    @ObservedObject var model: DesktopModel
    var body: some View {
        VStack(spacing: 0) {
            if let notice = model.notice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle").foregroundStyle(accent)
                    Text(notice).font(.callout)
                    Spacer()
                    Button { model.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("关闭提示")
                }
                .padding(.horizontal, 14).padding(.vertical, 8).background(accent.opacity(0.09))
                Divider()
            }
            if model.page != .workbench {
                HStack(spacing: 12) {
                    Button { model.page = .workbench } label: {
                        Label("返回工作台", systemImage: "chevron.left")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Text(model.page.rawValue).font(.headline)
                    Spacer()
                    if model.page == .terminal {
                        Button { model.openLocalTerminal() } label: { Label("新建终端", systemImage: "plus") }.controlSize(.small)
                    } else if model.page == .settings {
                        Button("文件同步") { model.page = .sync }.controlSize(.small)
                        Button("本地终端") { model.openLocalTerminal() }.controlSize(.small)
                        Button("管理中心") { model.page = .management }.controlSize(.small)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(Color(nsColor: .windowBackgroundColor))
                Divider()
            }
            Group {
                switch model.page {
                case .workbench: WorkbenchPage(model: model, web: model.workbench)
                case .management: ManagementPage(model: model, web: model.management)
                case .terminal: TerminalPage(model: model)
                case .sync: SyncPage(model: model)
                case .recording: DesktopSettingsPage(model: model)
                case .settings: DesktopSettingsPage(model: model)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(accent)
        .frame(minWidth: 1020, minHeight: 680)
        .alert("操作未完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("知道了") { model.error = nil } } message: { Text(model.error ?? "") }
        .sheet(item: $model.intentReview) { IntentReviewSheet(model: model, review: $0) }
        .sheet(item: $model.briefReview) { BriefReviewSheet(model: model, review: $0) }
        .sheet(item: $model.resourceReview) { review in
            VStack(alignment: .leading, spacing: 16) { Text("Vibe42 · \(review.title)").font(.title2.weight(.semibold)); Text("人工核对原始输出。").foregroundStyle(.secondary); ScrollView { Text(review.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 420); HStack { Spacer(); Button("完成") { model.resourceReview = nil } } }.padding(26).frame(width: 720)
        }
    }
}

struct WorkbenchPage: View {
    @ObservedObject var model: DesktopModel
    @ObservedObject var web: LocalWorkbenchSurface
    var body: some View {
        ZStack {
            WebSurface(webView: web.webView)
            if let failure = web.failure {
                EmptyWorkspace(icon: "internaldrive", title: "本地工作台", detail: failure, primary: "重新加载", action: { web.reload() }) {
                    Button("打开本地终端") { model.openLocalTerminal() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
            } else if web.loading { ProgressView("正在打开本地工作台…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
        }
    }
}

struct ManagementPage: View {
    @ObservedObject var model: DesktopModel
    @ObservedObject var web: WorkbenchWebSurface
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(web.policy.origin.host ?? "工作台", systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("登录管理中心") { model.loginWorkbench() }.disabled(!model.credentialPresent || model.busy || web.loading)
                Button { web.reload() } label: { Label("重新加载", systemImage: "arrow.clockwise") }
            }.padding(.horizontal, 18).padding(.vertical, 10)
            Divider()
            ZStack {
                WebSurface(webView: web.webView)
                if let failure = web.failure {
                    EmptyWorkspace(icon: "network", title: "连接管理中心", detail: failure + "\n" + web.policy.origin.absoluteString, primary: "重新加载", action: web.reload) {
                        Button("打开本地终端") { model.openLocalTerminal() }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
                } else if web.loading { ProgressView("正在连接工作台…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
            }
        }
    }
}

struct TerminalPage: View {
    @ObservedObject var model: DesktopModel
    @State private var evidence = ""
    var body: some View {
        if model.terminals.isEmpty {
            EmptyWorkspace(icon: "terminal", title: "从本机开始", detail: "选择一个工作目录，打开真实的本地终端。\n关联工作台执行时，Mac 会先核验任务、设备与目标。", primary: "选择目录，打开终端", action: model.openLocalTerminal) { Text("本地终端无需账号。远程执行需要设备凭据和已验证的提供方。").font(.caption).foregroundStyle(.secondary) }
        } else {
            VStack(spacing: 0) {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(model.terminals.filter { !model.hiddenTerminals.contains($0.id) }) { pane in
                            HStack(spacing: 10) {
                                Button { model.selectedTerminal = pane.id } label: { Label(pane.title, systemImage: "terminal").lineLimit(1).frame(maxWidth: 200) }.buttonStyle(.plain)
                                Button { model.closeTerminal(pane) } label: { Image(systemName: "xmark").font(.caption2) }.buttonStyle(.plain).help("收起视图，保留进程和历史")
                            }.padding(.horizontal, 14).padding(.vertical, 12).background(model.selectedTerminal == pane.id ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                            Divider()
                        }
                    }
                }.frame(height: 43)
                if let pane = model.terminal {
                    TerminalDetail(pane: pane, model: model)
                } else { Text("会话仍保留，可从左侧重新打开。").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
        }
    }
}
struct TerminalDetail: View {
    @ObservedObject var pane: TerminalPane
    @ObservedObject var model: DesktopModel
    @State private var evidence = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) { Text(pane.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled); Spacer(); Text(pane.state).font(.caption).foregroundStyle(.secondary); Button("复制") { pane.copySelection() }.disabled(!pane.ready); Button("粘贴…") { pane.paste() }.disabled(!pane.ready || !pane.live); Button("停止进程") { model.stopTerminal(pane) }.disabled(!pane.live) }.padding(.horizontal, 16).padding(.vertical, 10)
            if let failure = pane.failure { Text(failure).font(.caption).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
            WebSurface(webView: pane.webView).id(pane.id)
            if pane.runID != nil {
                HStack { TextField("可选：简报资料版本 ID，以逗号分隔", text: $evidence).textFieldStyle(.roundedBorder); Button("预览简报") { model.prepareBrief(for: pane, versionIDs: evidence.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }) }.disabled(model.busy) }.padding(12)
            }
        }
    }
}

struct SyncPage: View {
    @ObservedObject var model: DesktopModel
    @State private var projectID = ""
    @State private var mode = SyncMode.uploadOnly
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageIntro(title: "资料随工作流动", detail: "先建立服务端基线，再上传或下载。冲突和远端删除会保留本机原实体。")
                if let block = model.agentBlock { CapabilityNotice(text: block) }
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack { Text("关联项目").font(.caption).foregroundStyle(.secondary); Button("读取项目") { model.loadProjects() }.buttonStyle(.link).font(.caption).disabled(!model.credentialPresent || model.busy) }
                        if model.projects.isEmpty { TextField("从工作台复制项目 ID，或读取项目", text: $projectID).textFieldStyle(.roundedBorder).frame(minWidth: 220) }
                        else { Picker("项目", selection: $projectID) { Text("选择项目").tag(""); ForEach(model.projects) { Text($0.name).tag($0.id) } }.labelsHidden().frame(minWidth: 220) }
                    }
                    Picker("方向", selection: $mode) { Text("仅上传").tag(SyncMode.uploadOnly); Text("双向同步").tag(SyncMode.bidirectional) }.frame(width: 200)
                    Button("配对目录…") { model.pairDirectory(projectID: projectID, mode: mode) }.buttonStyle(.borderedProminent).disabled(model.agentSnapshot == nil || projectID.isEmpty || model.busy)
                }
                Divider()
                HStack { Text("已配对目录").font(.headline); Spacer(); Button("立即同步") { model.synchronize() }.disabled(model.agentSnapshot == nil || model.busy) }
                Text("冲突/保全数字统计仍保存的记录，包含历史保全，不代表已解决或未解决数量。").font(.caption).foregroundStyle(.secondary)
                if let snapshot = model.agentSnapshot, !snapshot.pairings.isEmpty {
                    ForEach(snapshot.pairings, id: \.id) { pairing in
                        let status = snapshot.status.sync.first { $0.pairingID == pairing.id }
                        let pending = status.map { String($0.pendingUploads) } ?? "—"
                        let conflicts = status.map { String($0.conflicts.count) } ?? "—"
                        VStack(alignment: .leading, spacing: 12) {
                            HStack { Image(systemName: "folder").font(.title2).foregroundStyle(accent); VStack(alignment: .leading, spacing: 4) { Text(pairing.directory.lastPathComponent).font(.headline); Text(pairing.directory.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }; Spacer(); Text(status == nil ? "状态尚未读取" : status?.phase == "ready" ? "基线就绪" : "需要建立基线").font(.caption).foregroundStyle(.secondary); Button("在 Finder 中显示") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: pairing.directory.path) } }
                            HStack { Text("项目 \(pairing.projectID)  ·  \(pairing.mode == .bidirectional ? "双向" : "仅上传")  ·  等待上传 \(pending)  ·  冲突/保全 \(conflicts)").font(.caption).foregroundStyle(.secondary); Spacer(); Button("重新授权目录…") { model.pairDirectory(projectID: pairing.projectID, mode: pairing.mode, renewPairingID: pairing.id) }.disabled(model.busy) }
                            if let status { ForEach(status.conflicts, id: \.id) { conflict in
                                HStack(alignment: .top) { Image(systemName: "doc.on.doc").foregroundStyle(.orange); VStack(alignment: .leading, spacing: 4) { Text(conflict.path).font(.callout); Text(conflict.reason).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }; Spacer(); if let url = conflict.preservedURL { Button("查看保全") { NSWorkspace.shared.activateFileViewerSelecting([url]) }; Button("恢复为新文件…") { model.restore(pairingID: pairing.id, conflict: conflict) }.disabled(model.busy) } }
                            } }
                        }.padding(.vertical, 8)
                        Divider()
                    }
                } else { Text("尚未配对目录。启用已签名的后台 Agent 后，选择普通本地资料目录。").foregroundStyle(.secondary).padding(.vertical, 25) }
                Text("默认排除秘密、Git 工作区、依赖目录、应用包、符号链接和云占位文件。离线过久或游标失效会重建基线；不会把未知状态当作已同步。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(30).frame(maxWidth: 1040, alignment: .leading)
        }
    }
}

struct RecordingPage: View {
    @ObservedObject var model: DesktopModel
    @State private var screen = ""
    @State private var systemAudio = true
    @State private var microphone = ""
    @State private var camera = ""
    @State private var marker = ""
    var state: RecordingState { model.captureSnapshot?.status.recordingState ?? .stopped }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageIntro(title: "保留现场，继续工作", detail: "屏幕、系统声音、麦克风和摄像头独立记录。录制只会在你明确点击开始后进行。")
                if let block = model.captureFailure { CapabilityNotice(text: block) }
                if [RecordingState.recording, .paused].contains(model.agentSnapshot?.status.recordingState ?? .stopped) {
                    HStack { Text("后台 Agent 仍在录制，停止后可使用前台采集。"); Button("停止后台录制") { model.stopBackgroundRecording() }.disabled(model.busy) }
                }
                HStack { Label(recordingStateLabel(state), systemImage: state == .recording ? "record.circle.fill" : "record.circle").foregroundStyle(state == .recording ? Color.red : Color.secondary); Spacer(); Button("刷新来源") { model.loadCaptureSources() }.disabled(model.captureSnapshot == nil || model.busy) }
                VStack(alignment: .leading, spacing: 18) {
                    if model.captureMode == "screen" { sourcePicker("屏幕或窗口", kind: "screen", selection: $screen); Toggle("同时记录该来源的系统声音", isOn: $systemAudio).disabled(screen.isEmpty) }
                    Divider()
                    sourcePicker("麦克风", kind: "microphone", selection: $microphone)
                    DisclosureGroup("更多来源") { sourcePicker("摄像头", kind: "camera", selection: $camera) }
                }.disabled(state == .recording || state == .paused || model.captureSnapshot == nil)
                HStack(spacing: 12) {
                    Button(state == .paused ? "继续录制" : "开始录制") { model.startRecording(screen: screen, systemAudio: systemAudio, microphone: microphone, camera: camera, resume: state == .paused) }.buttonStyle(.borderedProminent).disabled(model.captureSnapshot == nil || model.busy || state == .recording || (screen.isEmpty && microphone.isEmpty && camera.isEmpty))
                    Button("暂停") { model.stopRecording(pause: true) }.disabled(state != .recording || model.busy)
                    Button("停止并封存") { model.stopRecording(pause: false) }.disabled((state != .recording && state != .paused) || model.busy)
                }
                Divider()
                if let health = model.captureSnapshot?.health, state == .recording, !health.tracks.isEmpty {
                    Text("采集健康").font(.headline)
                    ForEach(health.tracks) { track in
                        HStack { Text(track.id).frame(width: 110, alignment: .leading); if let rms = track.rms { ProgressView(value: min(1, max(0, rms))).frame(width: 120) }; Text(track.idleScreen ? "屏幕静止，心跳正常" : (track.stalled ? "来源等待检查" : "采集中")).foregroundStyle(track.stalled ? Color.orange : Color.secondary); Spacer(); if let elapsed = track.secondsSinceWrite { Text("最近写入 \(elapsed, specifier: "%.1f") 秒前").foregroundStyle(.secondary) } }.font(.caption)
                    }
                    if let free = health.availableDiskBytes { Text("可用磁盘 \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) · 等待上传 \(health.queuedUploads)").font(.caption).foregroundStyle(.secondary) }
                    Divider()
                }
                if state == .recording {
                    HStack { TextField("为此刻添加标记", text: $marker); Button("标记此刻") { model.markRecording(marker); marker = "" } }.disabled(model.busy)
                }
                if !model.allRecordings.isEmpty {
                    let recordings = model.allRecordings
                    Text("本机录制记录").font(.headline)
                    ForEach(recordings) { recording in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(recording.startedAt.formatted(date: .abbreviated, time: .shortened)); Text(recording.localOnly ? "仅本机" : "已关联账号").foregroundStyle(.secondary)
                                Spacer(); Text("\(recording.segmentCount) 个分片 · " + ByteCountFormatter.string(fromByteCount: recording.localBytes, countStyle: .file)).font(.caption)
                                Button("播放") { model.previewRecording(recording.id) }.disabled(model.busy || ![RecordingState.stopped, .interrupted].contains(recording.state))
                                Button("导出封存副本…") { model.exportRecording(recording.id) }.disabled(model.busy || recording.state == .recording || recording.state == .prepared)
                            }
                            ForEach(recording.markers, id: \.id) { mark in Text("• " + mark.text).font(.caption).foregroundStyle(.secondary) }
                        }.padding(.vertical, 5)
                    }
                    Text("未登录时的录制保留在本机独立空间，不会在登录后自动归入账号。可导出后明确导入项目。").font(.caption).foregroundStyle(.secondary)
                    Divider()
                }
                Text("系统授权").font(.headline)
                Text("权限属于主应用。点击下方按钮申请系统授权；如系统要求，请重启应用后刷新来源。关闭来源窗口会中断当前录制，不会自动改录整个屏幕。").font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    permissionButton("屏幕", kind: .screen, status: model.captureSources.map { $0.screenAllowed ? "已允许" : "未允许" })
                    permissionButton("麦克风", kind: .microphone, status: permissionLabel(model.captureSources?.microphoneStatus))
                    permissionButton("摄像头", kind: .camera, status: permissionLabel(model.captureSources?.cameraStatus))
                }
                Text("原始分片始终保留，停止后生成可播放的 M4A 或 MP4。切换页面、关闭窗口不停止录制；退出应用会停止并封存。").font(.caption).foregroundStyle(.secondary)
            }.padding(30).frame(maxWidth: 1040, alignment: .leading)
        }.onChange(of: model.captureMode) { _, mode in if state != .recording && state != .paused { if mode == "audio" { screen = "" }; camera = "" } }
        .onChange(of: model.captureSnapshot?.activeSessionID, initial: true) { _, _ in
            guard let sources = model.captureSnapshot?.activeSources, !sources.isEmpty else { return }
            screen = sources["screen"] ?? ""; systemAudio = sources["system_audio"] != nil
            microphone = sources["microphone"] ?? ""; camera = sources["camera"] ?? ""
        }
    }
    func recordingStateLabel(_ state: RecordingState) -> String { switch state { case .prepared: return "等待开始"; case .recording: return "正在录制"; case .paused: return "已暂停"; case .stopped: return "未在录制"; case .interrupted: return "录制已中断" } }
    func permissionLabel(_ status: String?) -> String { ["authorized": "已允许", "denied": "已拒绝", "restricted": "受系统限制", "not_determined": "尚未授权"][status ?? ""] ?? "未检查" }
    func sourcePicker(_ title: String, kind: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("不录制").tag("")
            if !selection.wrappedValue.isEmpty && !(model.captureSources?.sources ?? []).contains(where: { (kind == "screen" ? $0.kind + ":" + $0.id : $0.id) == selection.wrappedValue }) { Text("当前来源 · " + selection.wrappedValue).tag(selection.wrappedValue) }
            ForEach((model.captureSources?.sources ?? []).filter { kind == "screen" ? ["display", "window"].contains($0.kind) : $0.kind == kind }, id: \.id) { source in Text(source.name).tag(kind == "screen" ? source.kind + ":" + source.id : source.id) }
        }.pickerStyle(.menu)
    }
    func permissionButton(_ title: String, kind: NativePermissionKind, status: String?) -> some View {
        VStack(alignment: .leading, spacing: 7) { Text("\(title) · \(status ?? "未检查")").font(.caption).foregroundStyle(.secondary); Button("授权\(title)…") { model.requestPermission(kind) }.disabled(model.captureSnapshot == nil || model.busy) }
    }
}

struct DesktopSettingsPage: View {
    @ObservedObject var model: DesktopModel
    @State private var identityBindingID = ""
    @State private var reportKind = V42ReadOnlyReport.resources
    var state: RecordingState { model.captureSnapshot?.status.recordingState ?? .stopped }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                settingsSection("录音与录屏", icon: "waveform") {
                    if let block = model.captureFailure { CapabilityNotice(text: block) }
                    HStack {
                        Text("快捷键：录音 ⌥⌘R · 录屏 ⌥⌘S · 随手记 ⌥⌘N").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("刷新设备") { model.loadCaptureSources() }.controlSize(.small).disabled(model.captureSnapshot == nil || model.busy)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                        GridRow {
                            Text("默认麦克风").foregroundStyle(.secondary)
                            sourcePicker("麦克风", kind: "microphone", selection: Binding(get: { model.defaultCaptureMicrophone }, set: { model.defaultCaptureMicrophone = $0 }))
                        }
                        GridRow {
                            Text("默认屏幕/窗口").foregroundStyle(.secondary)
                            sourcePicker("屏幕或窗口", kind: "screen", selection: Binding(get: { model.defaultCaptureScreen }, set: { model.defaultCaptureScreen = $0 }))
                        }
                        GridRow {
                            Text("系统声音").foregroundStyle(.secondary)
                            Toggle("录屏时同时录制系统声音", isOn: Binding(get: { model.defaultCaptureSystemAudio }, set: { model.defaultCaptureSystemAudio = $0 }))
                        }
                        GridRow {
                            Text("默认摄像头").foregroundStyle(.secondary)
                            sourcePicker("摄像头", kind: "camera", selection: Binding(get: { model.defaultCaptureCamera }, set: { model.defaultCaptureCamera = $0 }))
                        }
                    }
                    HStack(spacing: 10) {
                        permissionChip("屏幕", kind: .screen, status: model.captureSources.map { $0.screenAllowed ? "已允许" : "未允许" })
                        permissionChip("麦克风", kind: .microphone, status: permissionLabel(model.captureSources?.microphoneStatus))
                        permissionChip("摄像头", kind: .camera, status: permissionLabel(model.captureSources?.cameraStatus))
                        if [RecordingState.recording, .paused].contains(state) {
                            Spacer()
                            Button("停止当前录制", role: .destructive) { model.stopRecording(pause: false) }.controlSize(.small)
                        }
                    }
                    if !model.allRecordings.isEmpty {
                        DisclosureGroup("本机录制记录（\(model.allRecordings.count)）") {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(model.allRecordings) { recording in
                                    HStack {
                                        Text(recording.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                                        Text("\(recording.segmentCount) 分片 · " + ByteCountFormatter.string(fromByteCount: recording.localBytes, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                        Button("播放") { model.previewRecording(recording.id) }.controlSize(.small).disabled(model.busy || ![RecordingState.stopped, .interrupted].contains(recording.state))
                                        Button("导出…") { model.exportRecording(recording.id) }.controlSize(.small).disabled(model.busy || recording.state == .recording || recording.state == .prepared)
                                    }
                                }
                            }.padding(.top, 6)
                        }
                    }
                }

                settingsSection("CLI 引擎与自动安装", icon: "terminal") {
                    HStack {
                        Toggle("启动时后台自动安装缺失的 CLI", isOn: Binding(get: { model.autoInstallMissingCLIs }, set: { model.autoInstallMissingCLIs = $0 }))
                        Spacer()
                        Button("检查/安装全部") { model.installAllMissingCLIs() }.controlSize(.small)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.cliStatuses, id: \.tool) { item in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(item.state == "installed" ? Color.green : item.state == "installing" ? Color.orange : Color.secondary.opacity(0.4))
                                    .frame(width: 7, height: 7)
                                Text(LocalCLITool(rawValue: item.tool)?.title ?? item.tool).frame(width: 110, alignment: .leading)
                                Text(item.message ?? item.state).font(.caption).foregroundStyle(item.state == "failed" ? Color.orange : .secondary).lineLimit(1)
                                Spacer()
                                if item.state == "installing" {
                                    ProgressView().controlSize(.small)
                                } else if item.state != "installed" {
                                    Button("后台安装") { model.installCLI(item.tool) }.controlSize(.small)
                                }
                            }
                        }
                    }
                }

                settingsSection("账号与设备", icon: "person.crop.circle") {
                    HStack {
                        Text(model.deviceLabel).font(.headline)
                        Spacer()
                        Button("登录账号…") { model.loginNative() }.buttonStyle(.borderedProminent).disabled(model.credentialPresent || model.busy)
                        if model.nativeLoginInProgress { Button("取消") { model.cancelNativeLogin() } }
                        Button("导入凭据…") { model.importCredential() }.disabled(model.credentialPresent || model.busy)
                        if model.credentialPresent {
                            Button("退出") { model.signOut(revoke: false) }
                            Button("撤销设备…", role: .destructive) { model.signOut(revoke: true) }
                        }
                    }
                }

                settingsSection("系统通知", icon: "bell") {
                    HStack {
                        Text(model.notificationStatus).foregroundStyle(.secondary)
                        Spacer()
                        Button("允许系统通知…") { model.requestNotifications() }.disabled(model.busy)
                    }
                }

                DisclosureGroup("高级：后台 Agent · Vibe42 · 宿主配置") {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("后台 Agent", systemImage: "arrow.triangle.2.circlepath").font(.subheadline.weight(.semibold))
                            if let block = model.configuration.signingBlock { CapabilityNotice(text: block) }
                            HStack {
                                Button("启用…") { model.enableAgent() }.disabled(model.configuration.signingBlock != nil || model.busy)
                                Button("检查连接") { Task { await model.refreshAgent() } }.disabled(model.configuration.signingBlock != nil || !model.credentialPresent)
                                Button("停用…") { model.disableAgent() }.disabled(model.agentSnapshot == nil || model.busy)
                                Button("登录项设置") { SMAppService.openSystemSettingsLoginItems() }
                            }
                            if let failure = model.agentFailure { Text(failure).font(.caption).foregroundStyle(.orange) }
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Vibe42", systemImage: "network").font(.subheadline.weight(.semibold))
                            Text(model.v42Status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            HStack {
                                Button("加载可信矩阵…") { model.loadV42Trust() }.disabled(!model.credentialPresent || model.busy)
                                TextField("绑定 ID", text: $identityBindingID).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                                Button("关联身份…") { model.linkV42Identity(bindingID: identityBindingID) }.disabled(!model.v42Ready || identityBindingID.isEmpty || model.busy)
                            }
                            HStack {
                                Picker("只读报告", selection: $reportKind) { ForEach(V42ReadOnlyReport.allCases, id: \.self) { Text($0.title).tag($0) } }.frame(maxWidth: 260)
                                Button("读取") { model.readV42Report(reportKind, bindingID: identityBindingID) }.disabled(!model.v42AllowedReports.contains(reportKind) || identityBindingID.isEmpty || model.busy)
                            }
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 6) {
                            Label("宿主配置", systemImage: "lock.shield").font(.subheadline.weight(.semibold))
                            LabeledContent("工作台", value: model.configuration.webOrigin.absoluteString)
                            LabeledContent("后端", value: model.configuration.backendOrigin.absoluteString)
                            LabeledContent("主应用", value: model.configuration.mainBundleID)
                            LabeledContent("模式", value: model.configuration.development ? "开发" : "生产")
                        }.font(.caption)
                    }.padding(.top, 10)
                }
            }.padding(26).frame(maxWidth: 920, alignment: .leading)
        }
        .onAppear { if model.captureSnapshot != nil && model.captureSources == nil { model.loadCaptureSources() } }
    }
    func settingsSection<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) { Label(title, systemImage: icon).font(.headline); content().font(.callout); Divider().padding(.top, 4) }
    }
    func permissionLabel(_ status: String?) -> String { ["authorized": "已允许", "denied": "已拒绝", "restricted": "受限", "not_determined": "未授权"][status ?? ""] ?? "未检查" }
    func sourcePicker(_ title: String, kind: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text(kind == "camera" ? "不录制" : "自动选择默认设备").tag("")
            ForEach((model.captureSources?.sources ?? []).filter { kind == "screen" ? ["display", "window"].contains($0.kind) : $0.kind == kind }, id: \.id) { source in
                Text(source.name).tag(kind == "screen" ? source.kind + ":" + source.id : source.id)
            }
        }.labelsHidden().pickerStyle(.menu).frame(maxWidth: 320, alignment: .leading)
    }
    func permissionChip(_ title: String, kind: NativePermissionKind, status: String?) -> some View {
        Button("\(title)：\(status ?? "未检查")") { model.requestPermission(kind) }.controlSize(.small).disabled(model.captureSnapshot == nil || model.busy)
    }
}

struct IntentReviewSheet: View {
    @ObservedObject var model: DesktopModel
    let review: IntentReview
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("确认执行目标", systemImage: "checkmark.shield").font(.title2.weight(.semibold))
            Text("下列信息已从服务端重新取得。确认后还会再次核验设备归属、项目策略和当前版本。").foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 12) {
                row("操作", review.execution.action == .start ? "启动执行" : "打开已有执行")
                row("任务", review.execution.run.taskID)
                row("提供方", review.execution.run.provider)
                row("执行器", review.execution.run.agent)
                row("计算机", review.execution.binding.computer ?? "本机")
                row("工作区", review.execution.binding.workspace ?? "需选择已绑定仓库")
                row("仓库", review.execution.binding.repositoryRemote)
                row("Team / Profile", "\(review.execution.binding.team ?? "—") / \(review.execution.binding.profile ?? "—")")
            }.textSelection(.enabled)
            if review.execution.run.provider == "local_pty" && review.execution.run.agent != "shell" { Text("本机 CLI 默认完全访问：以当前 Mac 用户权限读写文件和执行命令。可在 Agent 聊天会话中选择受限模式。").font(.caption).foregroundStyle(.secondary) }
            Divider()
            Text("终端字节不会发送给工作台后端。任何简报都需另行预览后发送。").font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button("取消") { model.intentReview = nil }.keyboardShortcut(.cancelAction); Button(review.execution.action == .start ? "确认并启动" : "确认并打开") { model.confirmExecution(review) }.buttonStyle(.borderedProminent).disabled(model.busy) }
        }.padding(28).frame(width: 620).interactiveDismissDisabled(model.busy)
    }
    func row(_ key: String, _ value: String) -> some View { GridRow { Text(key).foregroundStyle(.secondary); Text(value).font(.system(.callout, design: .monospaced)).lineLimit(3) } }
}
struct BriefReviewSheet: View {
    @ObservedObject var model: DesktopModel
    let review: BriefReview
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("发送前预览简报").font(.title2.weight(.semibold))
            Text("只会发送下方已核验文本；服务端策略或内容变化后需要重新确认。").foregroundStyle(.secondary)
            ScrollView { Text(review.brief.text).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16) }.background(Color(nsColor: .textBackgroundColor)).frame(height: 360)
            Text("SHA-256  \(review.brief.sha256)").font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            if !review.canSend { Text("本地 shell 不会自动发送简报；可在确认内容后复制，再自行粘贴到终端。").font(.caption).foregroundStyle(.secondary) }
            HStack { Button("复制简报") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(review.brief.text, forType: .string) }; Spacer(); Button("取消") { model.briefReview = nil }; Button("确认发送简报") { model.sendBrief(review) }.buttonStyle(.borderedProminent).disabled(model.busy || !review.canSend) }
        }.padding(28).frame(width: 680)
    }
}
struct PageIntro: View {
    let title: String; let detail: String
    var body: some View { VStack(alignment: .leading, spacing: 9) { Text(title).font(.system(size: 26, weight: .semibold)); Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) } }
}
struct CapabilityNotice: View {
    let text: String
    var body: some View { Label { Text(text).font(.callout).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle") }.foregroundStyle(.secondary).padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8)) }
}
struct EmptyWorkspace<Secondary: View>: View {
    let icon: String; let title: String; let detail: String; let primary: String; let action: () -> Void
    @ViewBuilder var secondary: () -> Secondary
    var body: some View {
        VStack(spacing: 20) { Image(systemName: icon).font(.system(size: 45, weight: .ultraLight)).foregroundStyle(accent).accessibilityHidden(true); Text(title).font(.system(size: 28, weight: .semibold)); Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(5); Button(primary, action: action).buttonStyle(.borderedProminent).controlSize(.large); secondary() }.padding(50).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
