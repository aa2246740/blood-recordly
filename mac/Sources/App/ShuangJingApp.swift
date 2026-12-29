import AppKit
import SwiftUI

@main
struct ShuangJingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .frame(minWidth: 980, minHeight: 640)
                .onAppear { delegate.model = model }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建录制") { model.screen = .record }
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
        .onReceive(NotificationCenter.default.publisher(for: .openProject)) { note in
            if let url = note.object as? URL { model.openProject(url) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openVideo)) { note in
            if let url = note.object as? URL { model.openVideo(url) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .saveProject)) { _ in model.save() }
        .onReceive(NotificationCenter.default.publisher(for: .exportVideo)) { _ in model.beginExport() }
        .onReceive(NotificationCenter.default.publisher(for: .newRecording)) { _ in model.screen = .record }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        let ext = url.pathExtension.lowercased()
        if ext == "duojing" || ext == "json" {
            NotificationCenter.default.post(name: .openProject, object: url)
        } else {
            NotificationCenter.default.post(name: .openVideo, object: url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
