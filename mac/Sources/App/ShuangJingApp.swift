import AppKit
import SwiftUI

#if !STUDIO_SHOTS
@main
struct ShuangJingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("metal-rec", id: "main") {
            RootView(model: model)
                .ignoresSafeArea(.container, edges: .top)
                .frame(minWidth: 1050, minHeight: 660)
                .onAppear {
                    delegate.openWindow = openWindow
                    delegate.attach(model)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("悬浮录制条") { model.toggleFloatingLaunchBar() }
                    .disabled(model.showExport || model.recorder.isActive)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("新建录制") { model.leaveEditor() }
                    .disabled(model.showExport || model.recorder.isActive)
                    .keyboardShortcut("n", modifiers: [.command])
                Button("打开视频…") { model.chooseVideo() }
                    .disabled(model.showExport || model.recorder.isActive)
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("打开工程…") { model.chooseProject() }
                    .disabled(model.showExport || model.recorder.isActive)
                    .keyboardShortcut("o", modifiers: [.command])
            }
            CommandGroup(replacing: .undoRedo) {
                Button("撤销", action: model.undo)
                    .keyboardShortcut("z").disabled(model.undoStack.isEmpty || model.showExport)
                Button("重做", action: model.redo)
                    .keyboardShortcut("z", modifiers: [.shift, .command]).disabled(model.redoStack.isEmpty || model.showExport)
            }
            CommandGroup(replacing: .saveItem) {
                Button("保存工程") { model.save() }
                    .keyboardShortcut("s", modifiers: [.command])
                    .disabled(model.project == nil || model.showExport)
                Button("工程另存为…") { model.saveAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.project == nil || model.showExport)
            }
            CommandGroup(after: .importExport) {
                Button("导出…") { model.beginExport() }
                    .keyboardShortcut("e", modifiers: [.command])
                    .disabled(model.project == nil || model.showExport)
                Divider()
                Button("停止录制") { model.recorder.stop() }
                    .keyboardShortcut(".", modifiers: [.command, .shift])
                    .disabled(!model.recorder.isRecording)
            }
        }

        // 始终常驻 macOS 顶部状态栏，随时呼出悬浮录制条、快速开录或停止录制
        MenuBarExtra {
            RecordingMenu(model: model, recorder: model.recorder)
        } label: {
            RecordingMenuLabel(recorder: model.recorder)
        }
    }
}

#endif

private struct RecordingMenuLabel: View {
    @ObservedObject var recorder: ScreenRecorder

    var body: some View {
        switch recorder.phase {
        case .recording:
            // macOS 27 下在 MenuBarExtra label 里放 Text(style: .timer) 会触发布局死循环；
            // 实时计时已由底部悬浮条显示，菜单栏只保留轻量图标。
            Image(systemName: "record.circle.fill")
        case .countdown(let n):
            Text("\(n)")
        default:
            Image(systemName: "record.circle")
        }
    }
}

private struct RecordingMenu: View {
    @ObservedObject var model: AppModel
    @ObservedObject var recorder: ScreenRecorder

    var body: some View {
        switch recorder.phase {
        case .recording:
            Button("停止录制并打开编辑器") { recorder.stop() }
            Button("显示录制悬浮条") { model.showRecordingControls() }
            Divider()
            Button("取消录制（保留原视频）") {
                model.hud.cancelled = true
                recorder.stop()
            }
        case .countdown, .preparing:
            Button("取消录制") { recorder.cancelPending() }
        case .finishing:
            Text("正在保存录制…")
        default:
            Button(model.floatingBarVisible ? "隐藏桌面悬浮录制条" : "显示桌面悬浮录制条") {
                model.toggleFloatingLaunchBar()
            }
            Button("立即录制（\(model.captureSourceName)）") {
                model.startCurrentCapture(fromFloatingBar: true)
            }
            Button("框选区域录制…") {
                model.pickRegion(returnToFloatingBar: true)
            }
            Divider()
            Button("打开选源与工作台") { model.openStudioWindow() }
            Button("打开内置示例工程") { model.openDemo() }
            Button("导入视频…") { model.chooseVideo() }
            let recents = AppFiles.recents
            if !recents.isEmpty {
                Menu("最近工程") {
                    ForEach(recents, id: \.path) { url in
                        Button(url.deletingPathExtension().lastPathComponent) {
                            model.openProject(url)
                        }
                    }
                }
            }
            Divider()
            Button("退出 metal-rec") { NSApp.terminate(nil) }
        }
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            Group {
                switch model.screen {
                case .record:
                    if !model.recorder.isActive {
                        CaptureStudioView(model: model, catalog: model.catalog)
                    } else {
                        Button("显示录制控制栏") { model.showRecordingControls() }.buttonStyle(StudioButton())
                    }
                case .editor: EditorView(model: model)
                }
            }
            .disabled(model.showExport)
            .accessibilityHidden(model.showExport)
            if model.showExport {
                Color.black.opacity(0.62).ignoresSafeArea()
                ExportSheet(model: model).transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.showExport)
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .alert("metal-rec", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("好") { model.alert = nil }
        } message: {
            Text(model.alert ?? "")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private weak var model: AppModel?
    private var pendingURL: URL?
    private var initializedFloatingBar = false
    var openWindow: OpenWindowAction?

    func attach(_ model: AppModel) {
        self.model = model
        model.revealWindow = { [weak self] in
            self?.openWindow?(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        model.hideMainWindow = {
            for win in NSApp.windows where win.canBecomeMain && win.isVisible {
                win.orderOut(nil)
            }
        }
        if let url = pendingURL {
            pendingURL = nil
            initializedFloatingBar = true
            open(url)
            return
        }
        // 首次启动直接呼出桌面底部悬浮录制小条，不让大窗口遮挡桌面演示内容。
        if !initializedFloatingBar && model.project == nil && !model.recorder.isActive {
            initializedFloatingBar = true
            DispatchQueue.main.async {
                model.showFloatingLaunchBar()
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first { open(url) }
    }

    private func open(_ url: URL) {
        guard let model else { pendingURL = url; return }
        let ext = url.pathExtension.lowercased()
        if ext == "duojing" || ext == "json" {
            model.openProject(url)
        } else {
            model.openVideo(url)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model?.exportPhase == .running {
            model?.revealWindow?()
            return .terminateCancel
        }
        if let model, model.recorder.isActive {
            switch model.recorder.phase {
            case .preparing, .countdown:
                model.recorder.cancelPending()
                model.revealWindow?()
            case .recording:
                let prompt = NSAlert()
                prompt.messageText = "退出前要先停下录制吗？"
                prompt.informativeText = "停止后会先保存并打开工程。确认内容无误后，你可以再退出 metal-rec。"
                prompt.addButton(withTitle: "停止并保存")
                prompt.addButton(withTitle: "继续录制").keyEquivalent = "\u{1b}"
                if prompt.runModal() == .alertFirstButtonReturn { model.recorder.stop() }
            case .finishing:
                model.revealWindow?()
            case .idle, .failed:
                break
            }
            return .terminateCancel
        }
        guard model?.confirmLeavingProject() == false else { return .terminateNow }
        // 点红色关闭按钮时，最后一个窗口可能已经关闭。
        if !sender.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
            openWindow?(id: "main")
        }
        return .terminateCancel
    }

    /// 常驻顶部状态栏：关闭主窗口不退出应用，随时可从状态栏呼出悬浮录制条或退出。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if let model, model.project == nil, !model.recorder.isActive {
                model.showFloatingLaunchBar()
            } else {
                openWindow?(id: "main")
            }
        }
        return true
    }
}
