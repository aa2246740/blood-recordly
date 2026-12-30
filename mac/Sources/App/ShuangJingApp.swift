import AppKit
import SwiftUI

#if !STUDIO_SHOTS
@main
struct ShuangJingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @ObservedObject private var l10n = L10n.shared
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
                Button(L.t("悬浮录制条", "Floating Bar")) { model.toggleFloatingLaunchBar() }
                    .disabled(model.showExport || model.recorder.isActive)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button(L.t("新建录制", "New Recording")) { model.leaveEditor() }
                    .disabled(model.showExport || model.recorder.isActive)
                    .keyboardShortcut("n", modifiers: [.command])
                Button(L.t("导入视频…", "Import Video…")) { model.chooseVideo() }
                    .disabled(model.showExport || model.recorder.isActive)
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button(L.t("打开项目…", "Open Project…")) { model.chooseProject() }
                    .disabled(model.showExport || model.recorder.isActive)
                    .keyboardShortcut("o", modifiers: [.command])
            }
            CommandGroup(replacing: .undoRedo) {
                Button(L.t("撤销", "Undo"), action: model.undo)
                    .keyboardShortcut("z").disabled(model.undoStack.isEmpty || model.showExport)
                Button(L.t("重做", "Redo"), action: model.redo)
                    .keyboardShortcut("z", modifiers: [.shift, .command]).disabled(model.redoStack.isEmpty || model.showExport)
            }
            CommandGroup(replacing: .saveItem) {
                Button(L.t("保存项目", "Save Project")) { model.save() }
                    .keyboardShortcut("s", modifiers: [.command])
                    .disabled(model.project == nil || model.showExport)
                Button(L.t("另存为…", "Save As…")) { model.saveAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.project == nil || model.showExport)
            }
            CommandGroup(after: .importExport) {
                Button(L.t("导出视频…", "Export Video…")) { model.beginExport() }
                    .keyboardShortcut("e", modifiers: [.command])
                    .disabled(model.project == nil || model.showExport)
                Divider()
                Button(L.t("停止录制", "Stop Recording")) { model.recorder.stop() }
                    .keyboardShortcut(".", modifiers: [.command, .shift])
                    .disabled(!model.recorder.isRecording)
                Divider()
                Menu(L.t("语言 / Language", "Language / 语言")) {
                    ForEach(AppLanguage.allCases) { option in
                        Button {
                            l10n.language = option
                        } label: {
                            if l10n.language == option { Label(option.menuTitle, systemImage: "checkmark") }
                            else { Text(option.menuTitle) }
                        }
                    }
                }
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
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        switch recorder.phase {
        case .recording:
            Button(L.t("停止并编辑", "Stop & Edit")) { recorder.stop() }
            Button(L.t("显示录制条", "Show Recording Bar")) { model.showRecordingControls() }
            Divider()
            Button(L.t("取消录制（保留原片）", "Cancel (Keep Video)")) {
                model.hud.cancelled = true
                recorder.stop()
            }
        case .countdown, .preparing:
            Button(L.t("取消录制", "Cancel Recording")) { recorder.cancelPending() }
        case .finishing:
            Text(L.t("正在保存…", "Saving…"))
        default:
            Button(model.floatingBarVisible ? L.t("隐藏悬浮条", "Hide Floating Bar") : L.t("显示悬浮条", "Show Floating Bar")) {
                model.toggleFloatingLaunchBar()
            }
            Button(L.t("立即录制（\(model.captureSourceName)）", "Record (\(model.captureSourceName))")) {
                model.startCurrentCapture(fromFloatingBar: true)
            }
            Button(L.t("框选区域录制…", "Record Area…")) {
                model.pickRegion(returnToFloatingBar: true)
            }
            Divider()
            Button(L.t("打开主窗口", "Open Main Window")) { model.openStudioWindow() }
            Button(L.t("试用示例", "Try Demo")) { model.openDemo() }
            Button(L.t("导入视频…", "Import Video…")) { model.chooseVideo() }
            Button(L.t("打开项目…", "Open Project…")) { model.chooseProject() }
            let recents = AppFiles.recents
            if !recents.isEmpty {
                Menu(L.t("最近打开", "Open Recent")) {
                    ForEach(recents, id: \.path) { url in
                        Button(url.deletingPathExtension().lastPathComponent) {
                            model.openProject(url)
                        }
                    }
                }
            }
            Divider()
            Menu(L.t("语言 / Language", "Language / 语言")) {
                ForEach(AppLanguage.allCases) { option in
                    Button {
                        l10n.language = option
                    } label: {
                        if l10n.language == option { Label(option.menuTitle, systemImage: "checkmark") }
                        else { Text(option.menuTitle) }
                    }
                }
            }
            Divider()
            Button(L.t("退出 metal-rec", "Quit metal-rec")) { NSApp.terminate(nil) }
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
                        Button(L.t("显示录制条", "Show Recording Bar")) { model.showRecordingControls() }.buttonStyle(StudioButton())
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
            Button(L.t("好", "OK")) { model.alert = nil }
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
                prompt.messageText = L.t("退出前要先停止录制吗？", "Stop recording before quitting?")
                prompt.informativeText = L.t(
                    "停止后会先保存视频并打开编辑器，确认无误后再退出即可。",
                    "Your recording will be saved and opened in the editor before quitting."
                )
                prompt.addButton(withTitle: L.t("停止并保存", "Stop & Save"))
                prompt.addButton(withTitle: L.t("继续录制", "Keep Recording")).keyEquivalent = "\u{1b}"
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
