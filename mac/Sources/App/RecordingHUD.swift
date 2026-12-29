import AppKit
import SwiftUI

/// 允许浮条在不抢占前景演示窗口的前提下点击按钮、弹出原生菜单与拖动定位。
private final class FloatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 录制前与录制中共用一套紧贴胶囊尺寸的桌面悬浮窗，彻底无底部透明空气墙。
@MainActor
final class RecordingHUD {
    private(set) var panel: NSPanel?
    private weak var main: NSWindow?
    private var screen: NSScreen?
    private var savedCenterX: CGFloat?
    private var savedBottomY: CGFloat?
    var cancelled = false
    private(set) var startedFromFloatingBar = false

    func showLaunchBar(model: AppModel) {
        guard !model.recorder.isActive else { return }
        if panel?.identifier?.rawValue == "launch" {
            panel?.orderFrontRegardless()
            refreshLaunchBarSize()
            return
        }
        rememberPosition()
        closePanel()
        let hostScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = hostScreen?.visibleFrame else { return }
        screen = hostScreen
        let content = NSHostingView(rootView: FloatingLaunchBar(model: model, catalog: model.catalog))
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let origin = clampedOrigin(size: size, in: visible, centeredVertically: false)
        let window = makePanel(identifier: "launch", origin: origin, size: size, content: content)
        window.orderFrontRegardless()
        panel = window
    }

    func refreshLaunchBarSize() {
        guard let panel, panel.identifier?.rawValue == "launch",
              let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let target = content.fittingSize
        guard target.width > 10, target.height > 10 else { return }
        let current = panel.frame
        guard abs(current.width - target.width) > 1 || abs(current.height - target.height) > 1 else { return }
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame ?? current
        let midX = current.midX
        let minY = current.minY
        let clampedX = min(max(visible.minX + 12, midX - target.width / 2), visible.maxX - target.width - 12)
        let clampedY = min(max(visible.minY + 12, minY), visible.maxY - target.height - 12)
        panel.setFrame(CGRect(origin: CGPoint(x: clampedX, y: clampedY), size: target), display: true)
    }

    func hideLaunchBar() {
        guard panel?.identifier?.rawValue == "launch" else { return }
        rememberPosition()
        closePanel()
    }

    func start(fromFloatingBar: Bool = false) {
        cancelled = false
        startedFromFloatingBar = fromFloatingBar
        rememberPosition()
        if !fromFloatingBar {
            main = NSApp.mainWindow
            screen = main?.screen ?? panel?.screen ?? NSScreen.main
            main?.orderOut(nil)
        } else {
            screen = panel?.screen ?? NSScreen.main ?? NSScreen.screens.first
        }
    }

    func hideActiveBar() {
        guard let id = panel?.identifier?.rawValue, id != "launch" else { return }
        rememberPosition()
        closePanel()
    }

    func update(_ phase: RecordingPhase, recorder: ScreenRecorder, model: AppModel? = nil) {
        if case .countdown = phase, panel?.identifier?.rawValue == "countdown" { return }
        rememberPosition()
        closePanel()
        if !phase.isActive {
            if !startedFromFloatingBar {
                main?.makeKeyAndOrderFront(nil)
            }
            return
        }
        let hostScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = hostScreen?.visibleFrame else { return }
        screen = hostScreen
        let countdown: Bool
        if case .countdown = phase { countdown = true } else { countdown = false }
        let content = NSHostingView(rootView: RecordingControls(
            recorder: recorder,
            cancel: { [weak self] in
                self?.cancelled = true
                recorder.stop()
            },
            hideBar: { [weak self] in
                self?.hideActiveBar()
            }
        ))
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let origin = clampedOrigin(size: size, in: visible, centeredVertically: countdown)
        let window = makePanel(identifier: countdown ? "countdown" : "record",
                               origin: origin, size: size, content: content)
        window.orderFrontRegardless()
        panel = window
    }

    private func makePanel(identifier: String, origin: CGPoint, size: CGSize, content: NSView) -> NSPanel {
        let window = FloatingHUDPanel(contentRect: CGRect(origin: origin, size: size),
                                      styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        window.becomesKeyOnlyIfNeeded = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hasShadow = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = content
        return window
    }

    private func rememberPosition() {
        guard let panel, panel.identifier?.rawValue != "countdown" else { return }
        savedCenterX = panel.frame.midX
        savedBottomY = panel.frame.minY
        screen = panel.screen ?? screen
    }

    private func clampedOrigin(size: CGSize, in visible: CGRect, centeredVertically: Bool) -> CGPoint {
        if centeredVertically {
            return CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        }
        let targetX = (savedCenterX ?? visible.midX) - size.width / 2
        let targetY = savedBottomY ?? (visible.minY + 18)
        let x = min(max(visible.minX + 12, targetX), visible.maxX - size.width - 12)
        let y = min(max(visible.minY + 12, targetY), visible.maxY - size.height - 12)
        return CGPoint(x: x, y: y)
    }

    private func closePanel() {
        panel?.orderOut(nil)
        panel = nil
    }
}

/// 录制前桌面悬浮条：不遮挡前景演示窗口，所有菜单均用原生 Menu 按需弹出，底部无透明空气墙。
struct FloatingLaunchBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var catalog: CaptureCatalog

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.muted.opacity(0.65))
                .padding(.leading, 4)
                .help("拖动移动悬浮条位置")

            sourceMenu

            Theme.separator.frame(height: 22)

            HStack(spacing: 0) {
                Button { model.capture.microphone.toggle() } label: {
                    Image(systemName: model.capture.microphone ? "mic.fill" : "mic.slash")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 22)
                        .foregroundStyle(model.capture.microphone ? Theme.ice : Theme.muted)
                }
                .buttonStyle(StudioButton(plain: true, height: 32))
                .help(model.capture.microphone ? "关闭麦克风" : "开启麦克风")

                Menu {
                    Button {
                        model.capture.micDeviceID = nil
                        model.capture.microphone = true
                    } label: {
                        if model.capture.micDeviceID == nil { Label("系统默认麦克风", systemImage: "checkmark") }
                        else { Text("系统默认麦克风") }
                    }
                    ForEach(catalog.microphones) { input in
                        Button {
                            model.capture.micDeviceID = input.id
                            model.capture.microphone = true
                        } label: {
                            if model.capture.micDeviceID == input.id { Label(input.name, systemImage: "checkmark") }
                            else { Text(input.name) }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(Theme.muted)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("选择麦克风")
            }

            Button { model.capture.systemAudio.toggle() } label: {
                Image(systemName: model.capture.systemAudio ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 22)
                    .foregroundStyle(model.capture.systemAudio ? Theme.ice : Theme.muted)
            }
            .buttonStyle(StudioButton(plain: true, height: 32))
            .help(model.capture.systemAudio ? "关闭系统声音" : "开启系统声音")

            Theme.separator.frame(height: 22)

            compactMenu(
                title: model.capture.countdown == 0 ? "无" : "\(model.capture.countdown)秒",
                icon: "timer",
                selection: $model.capture.countdown,
                options: [(0, "无倒计时"), (3, "3 秒倒计时"), (5, "5 秒倒计时")]
            )

            compactMenu(
                title: "\(model.capture.fps) fps",
                icon: "film",
                selection: $model.capture.fps,
                options: [(60, "60 fps（推荐）"), (30, "30 fps")]
            )

            Theme.separator.frame(height: 22)

            Button { model.startCurrentCapture(fromFloatingBar: true) } label: {
                HStack(spacing: 7) {
                    Circle().fill(.white).frame(width: 10, height: 10)
                    Text("开始录制").font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 6)
            }
            .buttonStyle(StudioButton(highlighted: true, height: 36, radius: 18))
            .shadow(color: Theme.orange.opacity(0.25), radius: 8)
            .help("开始录制当前选定来源")

            Menu {
                Button { model.openStudioWindow() } label: {
                    Label("打开选源大窗（缩略图预览）", systemImage: "macwindow.on.rectangle")
                }
                Button { model.openDemo() } label: {
                    Label("打开内置示例工程", systemImage: "play.rectangle")
                }
                Button { model.chooseVideo() } label: {
                    Label("导入视频进行剪辑…", systemImage: "square.and.arrow.down")
                }
                Button { model.chooseProject() } label: {
                    Label("打开已有工程…", systemImage: "folder")
                }
                let recents = AppFiles.recents
                if !recents.isEmpty {
                    Divider()
                    Menu("最近工程") {
                        ForEach(recents, id: \.path) { url in
                            Button(url.deletingPathExtension().lastPathComponent) {
                                model.openProject(url)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .frame(width: 30, height: 32)
                    .background(.white.opacity(0.06), in: Circle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("工作台 / 示例 / 最近工程")

            SymbolButton(icon: "xmark", title: "隐藏到顶部状态栏") {
                model.hideFloatingLaunchBar()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.color("#181A20").opacity(0.95), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16)).allowsHitTesting(false))
        .contentShape(Capsule())
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .fixedSize()
    }

    private var sourceMenu: some View {
        Menu {
            Section("录制整个屏幕") {
                if catalog.displays.isEmpty {
                    Button("刷新屏幕列表") { Task { await catalog.reload() } }
                } else {
                    ForEach(catalog.displays) { item in
                        Button {
                            model.capture.mode = .screen
                            model.capture.displayID = item.id
                            model.capture.region = nil
                        } label: {
                            let active = model.capture.mode == .screen && model.selectedDisplay?.id == item.id
                            if active { Label(item.name, systemImage: "checkmark") }
                            else { Text(item.name) }
                        }
                    }
                }
            }
            Divider()
            Menu("录制单个窗口") {
                Button { model.openStudioWindow(mode: .window) } label: {
                    Label("打开缩略图预览选窗口…", systemImage: "rectangle.grid.2x2")
                }
                if !catalog.windows.isEmpty {
                    Divider()
                    ForEach(catalog.windows.prefix(15)) { item in
                        Button {
                            model.capture.mode = .window
                            model.capture.windowID = item.id
                        } label: {
                            let active = model.capture.mode == .window && model.selectedWindow?.id == item.id
                            if active { Label(item.label, systemImage: "checkmark") }
                            else { Text(item.label) }
                        }
                    }
                }
            }
            Button { model.pickRegion(returnToFloatingBar: true) } label: {
                Label(model.capture.mode == .region && model.capture.region != nil ? "重新框选区域…" : "框选录制区域…",
                      systemImage: "rectangle.dashed")
            }
            Divider()
            Button { Task { await catalog.reload() } } label: {
                Label("刷新来源列表", systemImage: "arrow.clockwise")
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: model.capture.mode.symbol).foregroundStyle(Theme.ice)
                Text(model.captureSourceName).font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1).frame(maxWidth: 118)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 11).frame(height: 34)
            .background(.white.opacity(0.07), in: Capsule())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("切换录屏来源（屏幕 / 窗口 / 区域）")
    }

    private func compactMenu(title: String, icon: String, selection: Binding<Int>, options: [(Int, String)]) -> some View {
        Menu {
            ForEach(options, id: \.0) { value, name in
                Button { selection.wrappedValue = value } label: {
                    if selection.wrappedValue == value { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }
            }
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                .padding(.horizontal, 9).frame(height: 32)
                .background(.white.opacity(0.06), in: Capsule())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
}

private struct RecordingControls: View {
    @ObservedObject var recorder: ScreenRecorder
    let cancel: () -> Void
    let hideBar: () -> Void

    var body: some View {
        Group {
            if case .countdown(let seconds) = recorder.phase {
                VStack(spacing: 6) {
                    Text("\(seconds)").font(.system(size: 62, weight: .bold, design: .rounded))
                        .contentTransition(.numericText(countsDown: true))
                    Button("取消", action: recorder.cancelPending).buttonStyle(StudioButton(plain: true))
                }.frame(width: 142, height: 142)
            } else {
                HStack(spacing: 10) {
                    switch recorder.phase {
                    case .recording:
                        Circle().fill(Theme.orange).frame(width: 9, height: 9)
                        if let start = recorder.startedAt {
                            TimelineView(.periodic(from: start, by: 1)) { context in
                                let elapsed = max(0, Int(context.date.timeIntervalSince(start)))
                                Text(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
                                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                                    .frame(width: 48, alignment: .leading)
                            }
                        }
                        Button(action: recorder.stop) { Label("停止并编辑", systemImage: "stop.fill") }
                            .buttonStyle(StudioButton(highlighted: true, height: 32, radius: 16))
                        SymbolButton(icon: "eye.slash", title: "隐藏浮条（顶部状态栏可随时停止）", action: hideBar)
                        SymbolButton(icon: "xmark", title: "取消录制，保留原视频", action: cancel)
                    case .preparing:
                        ProgressView().controlSize(.small)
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
        .overlay(Capsule().strokeBorder(.white.opacity(0.16)).allowsHitTesting(false))
        .contentShape(Capsule())
        .foregroundStyle(Theme.text).preferredColorScheme(.dark)
    }
}
