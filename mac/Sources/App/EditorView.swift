import SwiftUI

struct EditorView: View {
    @ObservedObject var model: AppModel
    @ViewState private var keyMonitor: Any?
    @ViewState private var hostWindow: NSWindow?

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.divider
            if let project = model.project {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        LiveStageView(model: model, project: project)
                        Transport(model: model, playback: model.playback, project: project)
                        Theme.divider
                        StudioTimeline(model: model, project: project)
                    }
                    Theme.separator
                    InspectorView(model: model, project: project)
                        .frame(width: 328)
                        .background(Theme.panel)
                }
            }
        }
        .background(EditorWindowReader { hostWindow = $0 })
        .onAppear {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard !model.showExport, model.alert == nil,
                      NSApp.modalWindow == nil,
                      let window = hostWindow, event.window === window,
                      window.attachedSheet == nil,
                      !(window.firstResponder is NSTextView),
                      event.modifierFlags.intersection([.option, .control, .command]).isEmpty else { return event }
                switch event.keyCode {
                case 49:
                    if !event.isARepeat { model.playback.toggle() }
                case 6:
                    if !event.isARepeat { model.addBlock(caption: false) }
                case 51, 117: model.removeSelection()
                case 53: model.selection = nil
                case 123: model.playback.seek(model.playback.position - 1 / model.sourceFPS)
                case 124: model.playback.seek(model.playback.position + 1 / model.sourceFPS)
                default: return event
                }
                return nil
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            model.playback.pause()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            SymbolButton(icon: "chevron.left", title: L.t("返回录制", "Back to Capture"), action: model.leaveEditor)
            Brand()
            Spacer()
            Button(action: { model.save() }) { Label(L.t("保存", "Save"), systemImage: "square.and.arrow.down") }
                .buttonStyle(StudioButton(plain: true)).help(L.t("保存项目  ⌘S", "Save Project  ⌘S"))
            Button(action: model.beginExport) {
                Label(L.t("导出", "Export"), systemImage: "square.and.arrow.up").frame(minWidth: 64)
            }
            .buttonStyle(StudioButton(highlighted: true, height: 32))
            .disabled(model.sourceDuration <= 0)
            .help(L.t("导出视频  ⌘E", "Export Video  ⌘E"))
        }
        .padding(.leading, 80).padding(.trailing, 18)
        .overlay {
            HStack(spacing: 8) {
                Image(systemName: "film").foregroundStyle(Theme.muted)
                Text(model.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                if model.dirty { Circle().fill(Theme.peach).frame(width: 6, height: 6).help(L.t("有未保存的修改", "Unsaved changes")) }
            }.frame(maxWidth: 400)
        }
        .frame(height: 54)
        .background(Theme.panel)
    }
}

private struct Transport: View {
    @ObservedObject var model: AppModel
    @ObservedObject var playback: Playback
    let project: StudioProject

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(TimeFormat.clock(playback.position))
                Text("/  " + TimeFormat.clock(model.sourceDuration)).foregroundStyle(Theme.muted)
            }.font(.system(size: 12, weight: .medium, design: .monospaced))
            Spacer()
            Text(String(format: "%.2f×", model.plan.frame(at: playback.position).scale))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.ice)
                .padding(.horizontal, 8).frame(height: 23)
                .background(Theme.ice.opacity(0.1), in: Capsule()).help(L.t("当前放大倍率", "Current zoom level"))
            SymbolButton(icon: project.audio ? "speaker.wave.2.fill" : "speaker.slash.fill", title: L.t("原声", "Audio")) {
                model.edit { $0.audio.toggle() }
            }
            Menu {
                ForEach([0.5, 1, 1.25, 1.5, 2], id: \.self) { rate in
                    Button(String(format: "%g×", rate)) { model.edit { $0.speed = rate } }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(String(format: "%g×", project.speed)).monospacedDigit()
                    Image(systemName: "chevron.down").font(.system(size: 9))
                }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(L.t("播放与导出倍速", "Playback & export speed"))
        }
        .overlay {
            HStack(spacing: 12) {
                SymbolButton(icon: "backward.end.fill", title: L.t("后退 1 秒", "Back 1s")) { playback.seek(playback.position - 1) }
                Button(action: playback.toggle) {
                    Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 14)).foregroundStyle(Theme.ink)
                        .frame(width: 34, height: 34).background(.white, in: Circle())
                }.buttonStyle(.plain).help(L.t("播放 / 暂停（空格）", "Play / Pause (Space)"))
                SymbolButton(icon: "forward.end.fill", title: L.t("前进 1 秒", "Forward 1s")) { playback.seek(playback.position + 1) }
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 12)
        .frame(height: 52)
    }
}

private struct EditorWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe(frame: .zero)
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.onWindow = onWindow
        if let w = nsView.window {
            DispatchQueue.main.async { onWindow(w) }
        }
    }
}
