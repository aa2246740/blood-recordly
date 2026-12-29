import AppKit
import SwiftUI

@main
struct ShuangJingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup(id: "main") {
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
            }
        }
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
        guard model?.confirmLeavingProject() == false else { return .terminateNow }
        // 点红色关闭按钮时，最后一个窗口可能已经关闭。
        if !sender.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
            openWindow?(id: "main")
        }
        return .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
