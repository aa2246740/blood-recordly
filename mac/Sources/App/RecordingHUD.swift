import SwiftUI

/// 浮条窗口与内容等大。倒计时单独显示，切到录制后立即释放原窗口。
@MainActor
final class RecordingHUD {
    private var panel: NSPanel?
    private weak var main: NSWindow?
    private var screen: NSScreen?
    var cancelled = false

    func start() {
        cancelled = false
        main = NSApp.mainWindow
        screen = main?.screen ?? NSScreen.main
        main?.orderOut(nil)
    }

    func update(_ phase: RecordingPhase, recorder: ScreenRecorder) {
        if case .countdown = phase, panel?.identifier?.rawValue == "countdown" { return }
        panel?.orderOut(nil)
        panel = nil
        if !phase.isActive {
            main?.makeKeyAndOrderFront(nil)
            return
        }
        guard let visible = screen?.visibleFrame else { return }
        let countdown: Bool
        if case .countdown = phase { countdown = true } else { countdown = false }
        let content = NSHostingView(rootView: RecordingControls(recorder: recorder) { [weak self] in
            self?.cancelled = true
            recorder.stop()
        })
        let size = content.fittingSize
        let origin = CGPoint(x: visible.midX - size.width / 2,
                             y: countdown ? visible.midY - size.height / 2 : visible.minY + 16)
        let window = NSPanel(contentRect: CGRect(origin: origin, size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier(countdown ? "countdown" : "record")
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hasShadow = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = content
        window.orderFrontRegardless()
        panel = window
    }
}

private struct RecordingControls: View {
    @ObservedObject var recorder: ScreenRecorder
    let cancel: () -> Void
    var body: some View {
        Group {
            if case .countdown(let seconds) = recorder.phase {
                VStack(spacing: 6) {
                    Text("\(seconds)").font(.system(size: 62, weight: .bold, design: .rounded))
                        .contentTransition(.numericText(countsDown: true))
                    Button("取消", action: recorder.cancelPending).buttonStyle(StudioButton(plain: true))
                }.frame(width: 142, height: 142)
            } else {
                HStack(spacing: 12) {
                    switch recorder.phase {
                    case .recording:
                        Circle().fill(Theme.orange).frame(width: 9, height: 9)
                        if let start = recorder.startedAt {
                            Text(start, style: .timer).font(.system(size: 13, weight: .medium, design: .monospaced))
                                .frame(width: 68)
                        }
                        Button(action: recorder.stop) { Label("停止并编辑", systemImage: "stop.fill") }
                            .buttonStyle(StudioButton(highlighted: true, height: 32, radius: 16))
                        SymbolButton(icon: "xmark", title: "取消录制，保留原视频", action: cancel)
                    case .preparing:
                        Text("准备录制…")
                        Button("取消", action: recorder.cancelPending).buttonStyle(StudioButton(plain: true))
                    default:
                        ProgressView().controlSize(.small)
                        Text("保存中…")
                    }
                }
                .padding(.horizontal, 14).frame(height: 48)
            }
        }
        .fixedSize()
        .background(Theme.control, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16)))
        .contentShape(Capsule())
        .foregroundStyle(Theme.text).preferredColorScheme(.dark)
    }
}
