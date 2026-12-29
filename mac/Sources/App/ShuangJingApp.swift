import AppKit
import SwiftUI

@main
struct ShuangJingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("双镜", id: "main") {
            RootView(model: model)
                .frame(minWidth: 980, minHeight: 640)
                .onAppear {
                    delegate.openWindow = openWindow
                    delegate.attach(model)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建录制") { model.leaveEditor(for: .record) }
                    .keyboardShortcut("n", modifiers: [.command])
                Button("打开视频…") { model.chooseVideo() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("打开工程…") { model.chooseProject() }
                    .keyboardShortcut("o", modifiers: [.command])
            }
            CommandGroup(replacing: .saveItem) {
                Button("保存工程") { model.save() }
                    .keyboardShortcut("s", modifiers: [.command])
                    .disabled(model.project == nil)
                Button("工程另存为…") { model.saveAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.project == nil)
            }
            CommandGroup(after: .importExport) {
                Button("导出…") { model.beginExport() }
                    .keyboardShortcut("e", modifiers: [.command])
                    .disabled(model.project == nil)
                Divider()
                Button("停止录制") { model.recorder.stop() }
                    .keyboardShortcut(".", modifiers: [.command, .shift])
                    .disabled(!model.recorder.isRecording)
            }
        }

        // 录制期间在菜单栏常驻一个小图标，主窗口被挡住时也能随时停止
        MenuBarExtra(isInserted: Binding(get: { model.recorder.isActive }, set: { _ in })) {
            RecordingMenu(recorder: model.recorder) { model.revealWindow?() }
        } label: {
            RecordingMenuLabel(recorder: model.recorder)
        }
    }
}

private struct RecordingMenuLabel: View {
    @ObservedObject var recorder: ScreenRecorder

    var body: some View {
        switch recorder.phase {
        case .recording:
            if let start = recorder.startedAt {
                Label { Text(start, style: .timer).monospacedDigit() } icon: { Image(systemName: "record.circle.fill") }
                    .labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "record.circle.fill")
            }
        case .countdown(let n):
            Text("双镜 \(n)")
        default:
            Image(systemName: "record.circle")
        }
    }
}

private struct RecordingMenu: View {
    @ObservedObject var recorder: ScreenRecorder
    let showWindow: () -> Void

    var body: some View {
        switch recorder.phase {
        case .recording:
            Button("停止录制并打开编辑器") { recorder.stop() }
        case .countdown, .preparing:
            Button("取消录制") { recorder.cancelPending() }
        case .finishing:
            Text("正在保存录制…")
        default:
            Text("双镜")
        }
        Divider()
        Button("显示双镜窗口", action: showWindow)
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            switch model.screen {
            case .welcome: WelcomeView(model: model)
            case .record: RecordView(model: model, catalog: model.catalog, recorder: model.recorder)
            case .editor: EditorView(model: model)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $model.showExport) { ExportSheet(model: model) }
        .alert("双镜", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("好") { model.alert = nil }
        } message: {
            Text(model.alert ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .saveProject)) { _ in model.save() }
        .onReceive(NotificationCenter.default.publisher(for: .exportVideo)) { _ in model.beginExport() }
        .onReceive(NotificationCenter.default.publisher(for: .newRecording)) { _ in model.leaveEditor(for: .record) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private weak var model: AppModel?
    private var pendingURL: URL?
    var openWindow: OpenWindowAction?

    func attach(_ model: AppModel) {
        self.model = model
        model.revealWindow = { [weak self] in
            // Window 使用固定 id，已打开时将它带到前台，关闭后重新创建。
            self?.openWindow?(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        if let url = pendingURL {
            pendingURL = nil
            open(url)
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
        if let model, model.recorder.isActive {
            switch model.recorder.phase {
            case .preparing, .countdown:
                model.recorder.cancelPending()
                model.revealWindow?()
            case .recording:
                let prompt = NSAlert()
                prompt.messageText = "退出前要先停下录制吗？"
                prompt.informativeText = "停止后会先保存并打开工程。确认内容无误后，你可以再退出双镜。"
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

    /// 录制中关掉窗口不退出应用（菜单栏仍可停止），否则录制会丢失。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(model?.recorder.isActive ?? false)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openWindow?(id: "main") }
        return true
    }
}
