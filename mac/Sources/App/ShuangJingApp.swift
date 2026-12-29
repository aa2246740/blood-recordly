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

        // 录制期间在菜单栏常驻一个小图标，主窗口被挡住时也能随时停止
        MenuBarExtra(isInserted: Binding(get: { model.recorder.isActive }, set: { _ in })) {
            RecordingMenu(recorder: model.recorder) { model.revealWindow?() }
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
            if let start = recorder.startedAt {
                Label { Text(start, style: .timer).monospacedDigit() } icon: { Image(systemName: "record.circle.fill") }
                    .labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "record.circle.fill")
            }
        case .countdown(let n):
            Text("metal-rec \(n)")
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
            Text("metal-rec")
        }
        Divider()
        Button("显示主窗口", action: showWindow)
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

    /// 录制中关掉窗口不退出应用（菜单栏仍可停止），否则录制会丢失。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(model?.recorder.isActive ?? false)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openWindow?(id: "main") }
        return true
    }
}
