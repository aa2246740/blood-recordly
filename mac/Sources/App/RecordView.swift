import SwiftUI

struct RecordView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var catalog: CaptureCatalog
    @ObservedObject var recorder: ScreenRecorder
    @StateObject private var form = RecordForm()

    private var mode: Int { form.mode }
    private var displayID: CGDirectDisplayID? { form.displayID }
    private var windowID: CGWindowID? { form.windowID }
    private var region: CGRect? { form.region }
    private var systemAudio: Bool { form.systemAudio }
    private var microphone: Bool { form.microphone }
    private var micID: String? { form.micID }
    private var fps: Int { form.fps }
    private var countdown: Int { form.countdown }
    private var showCursor: Bool { form.showCursor }

    var body: some View {
        VStack(spacing: 0) {
            header
            if recorder.isActive {
                recordingStage
            } else {
                formBody
            }
        }
        .background(Theme.ink)
        .foregroundStyle(Theme.text)
        .task { if !recorder.isActive { await catalog.reload() } }
        .onChange(of: catalog.displays.map(\.id)) { _, ids in
            if form.displayID == nil { form.displayID = ids.first }
        }
        .onChange(of: catalog.microphones.map(\.id)) { _, ids in
            if form.micID == nil { form.micID = ids.first }
        }
    }

    private var header: some View {
        HStack {
            Button {
                model.screen = model.project == nil ? .welcome : .editor
            } label: {
                Label("返回", systemImage: "chevron.left")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.muted)
            Spacer()
            Text("录制").font(.system(size: 15, weight: .semibold))
            Spacer()
            Button("刷新列表") { Task { await catalog.reload() } }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.blue)
                .font(.system(size: 13))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var formBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let err = catalog.errorMessage {
                    Text(err)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.bad)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.bad.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                }
                Picker("来源", selection: $form.mode) {
                    Text("显示器").tag(0)
                    Text("窗口").tag(1)
                    Text("区域").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                sourcePicker

                PanelCard(title: "声音") {
                    Toggle("系统声音", isOn: $form.systemAudio)
                    Toggle("麦克风", isOn: $form.microphone)
                    if microphone {
                        Picker("麦克风", selection: Binding(get: { form.micID ?? "" }, set: { form.micID = $0.isEmpty ? nil : $0 })) {
                            if catalog.microphones.isEmpty {
                                Text("未发现麦克风").tag("")
                            }
                            ForEach(catalog.microphones) { m in
                                Text(m.name).tag(m.id)
                            }
                        }
                        .labelsHidden()
                    }
                }
                PanelCard(title: "画面") {
                    Picker("帧率", selection: $form.fps) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                    .pickerStyle(.segmented)
                    Picker("开始前", selection: $form.countdown) {
                        Text("立即").tag(0)
                        Text("3 秒").tag(3)
                        Text("5 秒").tag(5)
                    }
                    .pickerStyle(.segmented)
                    Toggle("同时显示系统光标（轨迹仍会单独记录）", isOn: $form.showCursor)
                }
                Text("保存到 \(AppFiles.recordingsFolder.path)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                DuoButton(title: "开始录制", systemImage: "record.circle", prominent: true, tint: Theme.orange) {
                    start()
                }
                .disabled(!canStart)
                .opacity(canStart ? 1 : 0.45)
                if case .failed(let msg) = recorder.phase {
                    Text(msg).font(.system(size: 12)).foregroundStyle(Theme.bad)
                }
            }
            .padding(24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var sourcePicker: some View {
        switch mode {
        case 0, 2:
            PanelCard(title: mode == 0 ? "显示器" : "在哪块屏幕上框选") {
                if catalog.displays.isEmpty {
                    Text(catalog.loading ? "正在读取屏幕…" : "没有可用显示器")
                        .foregroundStyle(Theme.muted).font(.system(size: 13))
                } else {
                    Picker("显示器", selection: Binding(
                        get: { displayID ?? catalog.displays.first?.id ?? 0 },
                        set: { form.displayID = $0; form.region = nil }
                    )) {
                        ForEach(catalog.displays) { d in Text(d.name).tag(d.id) }
                    }
                    .labelsHidden()
                }
                if mode == 2 {
                    HStack {
                        Text(region.map { "已选 \(Int($0.width))×\(Int($0.height))" } ?? "尚未框选")
                            .font(.system(size: 13)).foregroundStyle(Theme.muted)
                        Spacer()
                        Button("框选区域") { pickRegion() }
                            .buttonStyle(.plain).foregroundStyle(Theme.orange)
                    }
                }
            }
        default:
            PanelCard(title: "窗口") {
                if catalog.windows.isEmpty {
                    Text(catalog.loading ? "正在读取窗口…" : "没有可录制的窗口")
                        .foregroundStyle(Theme.muted).font(.system(size: 13))
                } else {
                    Picker("窗口", selection: Binding(
                        get: { windowID ?? catalog.windows.first?.id ?? 0 },
                        set: { form.windowID = $0 }
                    )) {
                        ForEach(catalog.windows) { w in Text(w.label).tag(w.id) }
                    }
                    .labelsHidden()
                }
            }
        }
    }

    private var recordingStage: some View {
        VStack(spacing: 18) {
            Spacer()
            switch recorder.phase {
            case .countdown(let n):
                Text("\(n)").font(.system(size: 96, weight: .bold, design: .rounded)).foregroundStyle(Theme.orange)
                Text("录制即将开始").foregroundStyle(Theme.muted)
                DuoButton(title: "取消", systemImage: "xmark") { recorder.cancelPending() }
                    .frame(width: 180)
            case .recording:
                Circle().fill(Theme.bad).frame(width: 18, height: 18)
                if let start = recorder.startedAt {
                    Text(start, style: .timer).font(.system(size: 42, weight: .semibold, design: .monospaced))
                }
                Text("正在录制屏幕、声音与光标轨迹").foregroundStyle(Theme.muted)
                Text("关掉窗口后仍会录制。要停止，请点菜单栏的录制图标。")
                    .font(.callout).foregroundStyle(Theme.muted)
                DuoButton(title: "停止", systemImage: "stop.fill", prominent: true, tint: Theme.bad) { recorder.stop() }
                    .frame(width: 180)
            case .preparing, .finishing:
                ProgressView().controlSize(.large)
                Text(recorder.phase == .preparing ? "正在准备采集…" : "正在写入视频与轨迹…")
                    .foregroundStyle(Theme.muted)
            default:
                EmptyView()
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var selectedDisplay: CaptureCatalog.DisplayOption? {
        catalog.displays.first { $0.id == (displayID ?? catalog.displays.first?.id) }
    }

    private var canStart: Bool {
        switch mode {
        case 0: return selectedDisplay != nil
        case 1: return catalog.windows.contains { $0.id == (windowID ?? catalog.windows.first?.id) }
        default: return selectedDisplay != nil && region != nil
        }
    }

    private func pickRegion() {
        guard let d = selectedDisplay else { return }
        RegionPicker.pick(on: d.id) { rect in
            form.region = rect
        }
    }

    private func start() {
        let target: CaptureTarget
        switch mode {
        case 0:
            guard let d = selectedDisplay else { return }
            target = .display(d)
        case 1:
            let id = windowID ?? catalog.windows.first?.id
            guard let w = catalog.windows.first(where: { $0.id == id }) else { return }
            target = .window(w)
        default:
            guard let d = selectedDisplay, let region else { return }
            target = .region(d, region)
        }
        let req = RecordingRequest(
            target: target,
            systemAudio: systemAudio,
            microphone: microphone,
            microphoneID: microphone ? micID : nil,
            fps: fps,
            showSystemCursor: showCursor,
            outputFolder: AppFiles.recordingsFolder
        )
        recorder.start(req, countdown: countdown) { result in
            switch result {
            case .success(let rec):
                model.acceptRecording(rec)
            case .failure(let error):
                model.revealWindow?()
                model.alert = error.localizedDescription
            }
        }
    }
}

/// 录制表单状态。命令行工具链没有 SwiftUI 宏插件，不能使用 @State。
final class RecordForm: ObservableObject {
    @Published var mode = 0
    @Published var displayID: CGDirectDisplayID?
    @Published var windowID: CGWindowID?
    @Published var region: CGRect?
    @Published var systemAudio = true
    @Published var microphone = false
    @Published var micID: String?
    @Published var fps = 60
    @Published var countdown = 3
    @Published var showCursor = false
}
