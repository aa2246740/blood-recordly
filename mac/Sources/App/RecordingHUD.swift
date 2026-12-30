import AppKit
import ScreenCaptureKit
import SwiftUI

/// 允许浮条与选源面板在不抢占前景演示窗口的前提下点击按钮、弹出原生菜单与拖动定位。
private final class FloatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 让非激活状态下的悬浮条在第一次鼠标按下时就立即响应拖拽或点击，无需先点一次激活窗口。
private final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 原生 AppKit 拖拽热区：在 `.nonactivatingPanel` + `NSHostingView` 下稳定接管窗口拖动，
/// 支持胶囊圆角外点击穿透（零空气墙）以及多显示器自由拖动。
private final class HUDDragNSView: NSView {
    var capsuleClip = false
    var showHandCursor = false
    var onMoved: (() -> Void)?
    var onDragEnd: (() -> Void)?

    private var dragStartOrigin: CGPoint?
    private var dragStartScreen: CGPoint?
    private var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if capsuleClip {
            let radius = bounds.height / 2
            let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
            guard path.contains(local) else { return nil }
        }
        return self
    }

    override func resetCursorRects() {
        guard showHandCursor else { return }
        addCursorRect(bounds, cursor: dragging ? .closedHand : .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        dragStartOrigin = window.frame.origin
        dragStartScreen = window.convertPoint(toScreen: event.locationInWindow)
        dragging = true
        if showHandCursor {
            window.invalidateCursorRects(for: self)
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let startOrigin = dragStartOrigin, let startScreen = dragStartScreen else { return }
        let currentScreen = window.convertPoint(toScreen: event.locationInWindow)
        let dx = currentScreen.x - startScreen.x
        let dy = currentScreen.y - startScreen.y
        var next = CGPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)
        let size = window.frame.size
        let screens = NSScreen.screens
        let targetScreen = screens.first { $0.frame.contains(currentScreen) } ?? window.screen ?? NSScreen.main
        if let visible = targetScreen?.visibleFrame {
            let union = screens.map(\.visibleFrame).reduce(visible) { $0.union($1) }
            let minX = (screens.count > 1 ? union.minX : visible.minX) + 8
            let maxX = (screens.count > 1 ? union.maxX : visible.maxX) - size.width - 8
            let minY = visible.minY + 8
            let maxY = visible.maxY - size.height - 8
            if maxX >= minX { next.x = min(max(minX, next.x), maxX) }
            if maxY >= minY { next.y = min(max(minY, next.y), maxY) }
        }
        window.setFrameOrigin(next)
        onMoved?()
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragging = dragging
        dragStartOrigin = nil
        dragStartScreen = nil
        dragging = false
        if showHandCursor {
            window?.invalidateCursorRects(for: self)
            NSCursor.openHand.set()
        }
        if wasDragging {
            onDragEnd?()
        }
    }
}

private struct HUDDragArea: NSViewRepresentable {
    var capsuleClip = false
    var showHandCursor = false
    var tip: String? = nil
    var onMoved: () -> Void
    var onDragEnd: () -> Void

    func makeNSView(context: Context) -> HUDDragNSView {
        let view = HUDDragNSView()
        view.capsuleClip = capsuleClip
        view.showHandCursor = showHandCursor
        view.toolTip = tip
        view.onMoved = onMoved
        view.onDragEnd = onDragEnd
        return view
    }

    func updateNSView(_ view: HUDDragNSView, context: Context) {
        view.capsuleClip = capsuleClip
        view.showHandCursor = showHandCursor
        view.toolTip = tip
        view.onMoved = onMoved
        view.onDragEnd = onDragEnd
    }
}

/// 选中屏幕或窗口时在对应区域边缘轻闪一下柔和选区边框，点击完全穿透不拦截鼠标。
@MainActor
private enum SourceHighlightOverlay {
    private static var currentWindow: NSWindow?
    private static var dismissTask: Task<Void, Never>?

    static func flash(quartzRect: CGRect, isScreen: Bool) {
        dismissTask?.cancel()
        currentWindow?.orderOut(nil)
        currentWindow = nil
        guard quartzRect.width > 16, quartzRect.height > 16 else { return }

        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let cocoaRect = CGRect(
            x: quartzRect.minX,
            y: primaryHeight - quartzRect.maxY,
            width: quartzRect.width,
            height: quartzRect.height
        )
        let window = NSWindow(contentRect: cocoaRect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.alphaValue = 0

        let view = NSView(frame: CGRect(origin: .zero, size: cocoaRect.size))
        view.wantsLayer = true
        let border = CALayer()
        border.frame = view.bounds.insetBy(dx: isScreen ? 3 : 1, dy: isScreen ? 3 : 1)
        border.cornerRadius = isScreen ? 8 : 12
        border.borderWidth = 3.5
        border.borderColor = NSColor(calibratedRed: 1.0, green: 0.353, blue: 0.149, alpha: 0.95).cgColor
        border.backgroundColor = NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.23, alpha: 0.06).cgColor
        view.layer?.addSublayer(border)
        window.contentView = view
        window.orderFrontRegardless()
        currentWindow = window

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            window.animator().alphaValue = 1
        }
        dismissTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(560))
            guard !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.26
                window.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in
                    if currentWindow === window {
                        window.orderOut(nil)
                        currentWindow = nil
                    }
                }
            })
        }
    }
}

/// 录制前与录制中共用一套紧贴胶囊尺寸的桌面悬浮窗，彻底无底部透明空气墙；
/// 选源预览弹窗按需弹出并在关闭后立即销毁。
@MainActor
final class RecordingHUD {
    private(set) var panel: NSPanel?
    private(set) var sourcePickerPanel: NSPanel?
    private weak var main: NSWindow?
    private var screen: NSScreen?
    private var savedCenterX: CGFloat?
    private var savedBottomY: CGFloat?
    private var pickerOnClose: (() -> Void)?
    private var pickerLocalMonitor: Any?
    private var pickerGlobalMonitor: Any?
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
        let content = DraggableHostingView(rootView: FloatingLaunchBar(
            model: model,
            catalog: model.catalog,
            onDragMoved: { [weak self] in
                self?.rememberPosition()
                self?.repositionSourcePicker()
            },
            onDragEnd: { [weak self] in
                self?.rememberPosition()
                self?.repositionSourcePicker()
            }
        ))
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
        repositionSourcePicker()
    }

    func hideLaunchBar() {
        closeSourcePicker()
        guard panel?.identifier?.rawValue == "launch" else { return }
        rememberPosition()
        closePanel()
    }

    func showSourcePicker(model: AppModel, onClose: @escaping () -> Void) {
        guard !model.recorder.isActive else { return }
        pickerOnClose = onClose
        if let picker = sourcePickerPanel {
            repositionSourcePicker()
            picker.orderFrontRegardless()
            return
        }
        let view = FloatingSourcePickerView(model: model, catalog: model.catalog) { [weak self] in
            self?.closeSourcePicker()
        }
        let content = DraggableHostingView(rootView: view)
        content.layoutSubtreeIfNeeded()
        let size = sourcePickerTargetSize(model: model, fallback: content.fittingSize)
        let origin = sourcePickerOrigin(for: size)
        let picker = makePanel(identifier: "source-picker", origin: origin, size: size, content: content)
        picker.orderFrontRegardless()
        sourcePickerPanel = picker
        installPickerMonitors()
    }

    func refreshSourcePickerLayout() {
        guard let picker = sourcePickerPanel, let content = picker.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let target = content.fittingSize
        guard target.width > 100, target.height > 100 else { return }
        let origin = sourcePickerOrigin(for: target)
        picker.setFrame(CGRect(origin: origin, size: target), display: true)
    }

    func repositionSourcePicker() {
        guard let picker = sourcePickerPanel else { return }
        let origin = sourcePickerOrigin(for: picker.frame.size)
        picker.setFrameOrigin(origin)
    }

    func closeSourcePicker() {
        removePickerMonitors()
        sourcePickerPanel?.orderOut(nil)
        sourcePickerPanel = nil
        let cb = pickerOnClose
        pickerOnClose = nil
        cb?()
    }

    func start(fromFloatingBar: Bool = false) {
        cancelled = false
        startedFromFloatingBar = fromFloatingBar
        closeSourcePicker()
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
        closeSourcePicker()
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
        let content = DraggableHostingView(rootView: RecordingControls(
            recorder: recorder,
            cancel: { [weak self] in
                self?.cancelled = true
                recorder.stop()
            },
            hideBar: { [weak self] in
                self?.hideActiveBar()
            },
            onDragMoved: { [weak self] in
                self?.rememberPosition()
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
        window.isMovable = true
        window.isMovableByWindowBackground = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hasShadow = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = content
        return window
    }

    private func sourcePickerTargetSize(model: AppModel, fallback: CGSize) -> CGSize {
        if fallback.width >= 300 && fallback.height >= 180 { return fallback }
        if model.catalog.needsPermission || model.catalog.errorMessage != nil {
            return CGSize(width: 440, height: 256)
        }
        return CGSize(width: 560, height: 390)
    }

    private func sourcePickerOrigin(for size: CGSize) -> CGPoint {
        let hostScreen = panel?.screen ?? screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = hostScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        guard let anchor = panel?.frame else {
            return CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 84)
        }
        let gap: CGFloat = 10
        let x = min(max(visible.minX + 12, anchor.midX - size.width / 2), visible.maxX - size.width - 12)
        let aboveY = anchor.maxY + gap
        let y: CGFloat
        if aboveY + size.height <= visible.maxY - 8 {
            y = aboveY
        } else {
            y = max(visible.minY + 12, anchor.minY - gap - size.height)
        }
        return CGPoint(x: x, y: y)
    }

    private func installPickerMonitors() {
        removePickerMonitors()
        pickerLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let picker = self.sourcePickerPanel else { return event }
            if event.type == .keyDown && event.keyCode == 53 {
                self.closeSourcePicker()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                let targetWindow = event.window
                if targetWindow !== picker && targetWindow !== self.panel {
                    self.closeSourcePicker()
                }
            }
            return event
        }
        pickerGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closeSourcePicker()
            }
        }
    }

    private func removePickerMonitors() {
        if let m = pickerLocalMonitor { NSEvent.removeMonitor(m); pickerLocalMonitor = nil }
        if let m = pickerGlobalMonitor { NSEvent.removeMonitor(m); pickerGlobalMonitor = nil }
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

private struct HUDDragDivider: View {
    var onMoved: () -> Void
    var onDragEnd: () -> Void

    var body: some View {
        ZStack {
            Theme.separator.frame(height: 22).allowsHitTesting(false)
            HUDDragArea(capsuleClip: false, showHandCursor: true, tip: L.t("拖动调整位置", "Drag to move"),
                        onMoved: onMoved, onDragEnd: onDragEnd)
        }
        .frame(width: 12, height: 34)
    }
}

/// 录制前桌面悬浮条：左侧手柄与分隔区均可自由拖动；点击来源直接弹出带实时缩略图的悬浮预览面板，底部无透明空气墙。
struct FloatingLaunchBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var catalog: CaptureCatalog
    @ObservedObject private var l10n = L10n.shared
    var onDragMoved: () -> Void = {}
    var onDragEnd: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .allowsHitTesting(false)
                HUDDragArea(capsuleClip: false, showHandCursor: true, tip: L.t("拖动调整位置", "Drag to move"),
                            onMoved: onDragMoved, onDragEnd: onDragEnd)
            }
            .frame(width: 26, height: 34)
            .accessibilityLabel(L.t("拖动悬浮条", "Drag Floating Bar"))

            sourceButton

            HUDDragDivider(onMoved: onDragMoved, onDragEnd: onDragEnd)

            HStack(spacing: 0) {
                Button { model.capture.microphone.toggle() } label: {
                    Image(systemName: model.capture.microphone ? "mic.fill" : "mic.slash")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 22)
                        .foregroundStyle(model.capture.microphone ? Theme.ice : Theme.muted)
                }
                .buttonStyle(StudioButton(plain: true, height: 32))
                .help(model.capture.microphone ? L.t("关闭麦克风", "Mute Microphone") : L.t("开启麦克风", "Turn Microphone On"))

                Menu {
                    Button {
                        model.capture.micDeviceID = nil
                        model.capture.microphone = true
                    } label: {
                        if model.capture.micDeviceID == nil { Label(L.t("系统默认", "System Default"), systemImage: "checkmark") }
                        else { Text(L.t("系统默认", "System Default")) }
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
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L.t("选择麦克风", "Select Microphone"))
            }

            Button { model.capture.systemAudio.toggle() } label: {
                Image(systemName: model.capture.systemAudio ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 22)
                    .foregroundStyle(model.capture.systemAudio ? Theme.ice : Theme.muted)
            }
            .buttonStyle(StudioButton(plain: true, height: 32))
            .help(model.capture.systemAudio ? L.t("关闭系统声音", "Mute System Audio") : L.t("开启系统声音", "Record System Audio"))

            HUDDragDivider(onMoved: onDragMoved, onDragEnd: onDragEnd)

            compactMenu(
                title: model.capture.countdown == 0 ? L.t("无", "Off") : L.t("\(model.capture.countdown) 秒", "\(model.capture.countdown)s"),
                icon: "timer",
                selection: $model.capture.countdown,
                options: [
                    (0, L.t("无倒计时", "No Countdown")),
                    (3, L.t("3 秒", "3 Seconds")),
                    (5, L.t("5 秒", "5 Seconds"))
                ]
            )

            compactMenu(
                title: "\(model.capture.fps) fps",
                icon: "film",
                selection: $model.capture.fps,
                options: [
                    (60, L.t("60 fps（推荐）", "60 fps (Recommended)")),
                    (30, "30 fps")
                ]
            )

            HUDDragDivider(onMoved: onDragMoved, onDragEnd: onDragEnd)

            Button { model.startCurrentCapture(fromFloatingBar: true) } label: {
                HStack(spacing: 7) {
                    Circle().fill(.white).frame(width: 10, height: 10)
                    Text(L.t("开始录制", "Record")).font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 6)
            }
            .buttonStyle(StudioButton(highlighted: true, height: 36, radius: 18))
            .shadow(color: Theme.orange.opacity(0.25), radius: 8)
            .help(L.t("开始录制当前画面", "Start recording selected source"))

            Menu {
                Button { model.openStudioWindow() } label: {
                    Label(L.t("打开主窗口", "Open Main Window"), systemImage: "macwindow.on.rectangle")
                }
                Button { model.openDemo() } label: {
                    Label(L.t("试用示例", "Try Demo"), systemImage: "play.rectangle")
                }
                Button { model.chooseVideo() } label: {
                    Label(L.t("导入视频…", "Import Video…"), systemImage: "square.and.arrow.down")
                }
                Button { model.chooseProject() } label: {
                    Label(L.t("打开项目…", "Open Project…"), systemImage: "folder")
                }
                let recents = AppFiles.recents
                if !recents.isEmpty {
                    Divider()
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
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .frame(width: 30, height: 32)
                    .background(.white.opacity(0.06), in: Circle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(L.t("更多选项", "More Options"))

            SymbolButton(icon: "xmark", title: L.t("隐藏悬浮条", "Hide Floating Bar")) {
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

    private var sourceButton: some View {
        let needsPerm = catalog.needsPermission || (catalog.loadedOnce && catalog.errorMessage != nil)
        return Button { model.toggleSourcePicker() } label: {
            HStack(spacing: 6) {
                Image(systemName: model.capture.mode.symbol)
                    .foregroundStyle(needsPerm ? Theme.peach : Theme.ice)
                Text(needsPerm ? L.t("需要录屏权限", "Grant Access") : model.captureSourceName)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 124)
                Image(systemName: model.sourcePickerVisible ? "chevron.down" : "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(model.sourcePickerVisible ? Theme.orange : Theme.muted)
            }
            .padding(.horizontal, 11).frame(height: 34)
            .background(model.sourcePickerVisible ? Theme.orange.opacity(0.18) : .white.opacity(0.075), in: Capsule())
            .overlay(Capsule().strokeBorder(model.sourcePickerVisible ? Theme.orange.opacity(0.75) : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(L.t("选择录制画面（全屏 / 窗口 / 区域）", "Choose capture source (Screen / Window / Area)"))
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

/// 悬浮选源预览面板：点击浮条来源按钮即时弹出，提供屏幕/窗口/区域实时缩略图卡片与权限引导。
struct FloatingSourcePickerView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var catalog: CaptureCatalog
    let close: () -> Void

    private var mode: SourceMode { model.capture.mode }

    private var panelSize: CGSize {
        if catalog.needsPermission || catalog.errorMessage != nil {
            return CGSize(width: 440, height: 256)
        }
        switch mode {
        case .screen:
            return catalog.displays.count <= 1 ? CGSize(width: 468, height: 348) : CGSize(width: 580, height: 368)
        case .window:
            return CGSize(width: 580, height: 408)
        case .region:
            return CGSize(width: 468, height: 386)
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Segments(
                    value: $model.capture.mode,
                    choices: SourceMode.allCases.map { ($0, $0.title, $0.symbol) },
                    height: 30
                )
                SymbolButton(icon: "arrow.clockwise", title: L.t("刷新预览", "Refresh")) {
                    Task { await catalog.reload() }
                }
                .disabled(catalog.loading)
                SymbolButton(icon: "xmark", title: L.t("关闭", "Close"), action: close)
            }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(14)
        .frame(width: panelSize.width, height: panelSize.height)
        .background(Theme.color("#15171D").opacity(0.97), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.15), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .onChange(of: model.capture.mode) { _, _ in
            DispatchQueue.main.async { model.hud.refreshSourcePickerLayout() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            #if !STUDIO_SHOTS
            if !catalog.loading && (catalog.needsPermission || catalog.displays.isEmpty) {
                Task { await catalog.reload() }
            }
            #endif
        }
    }

    @ViewBuilder private var content: some View {
        if catalog.needsPermission || catalog.errorMessage != nil {
            VStack(spacing: 14) {
                Image(systemName: "display.badge.checkmark")
                    .font(.system(size: 36))
                    .foregroundStyle(Theme.peach)
                Text(L.t("开启屏幕录制权限", "Screen Recording Permission"))
                    .font(.system(size: 15, weight: .semibold))
                Text(catalog.errorMessage ?? L.t(
                    "开启后即可实时预览画面并开始 60 fps 录屏。",
                    "Allow access to preview your screen and record at 60 fps."
                ))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18)
                HStack(spacing: 10) {
                    Button(L.t("前往开启", "Open Settings")) {
                        CaptureCatalog.requestScreenCapturePermission()
                        Task { await catalog.reload() }
                    }
                    .buttonStyle(StudioButton(highlighted: true, height: 34, radius: 10))
                    Button(L.t("已开启，刷新", "Refresh")) {
                        Task { await catalog.reload() }
                    }
                    .buttonStyle(StudioButton(height: 34, radius: 10))
                }
                Button {
                    close()
                    model.openDemo()
                } label: {
                    Text(L.t("先试试示例项目 →", "Try the demo project →"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ice)
                }
                .buttonStyle(.plain)
            }
        } else if catalog.loading && !catalog.loadedOnce {
            VStack(spacing: 10) {
                ProgressView()
                Text(L.t("正在加载画面预览…", "Loading previews…")).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        } else {
            switch mode {
            case .screen:
                screenGrid
            case .window:
                windowGrid
            case .region:
                regionPreview
            }
        }
    }

    @ViewBuilder private var screenGrid: some View {
        if catalog.displays.isEmpty {
            emptyState(L.t("没有检测到可用显示器", "No displays found"))
        } else if catalog.displays.count == 1, let item = catalog.displays.first {
            VStack(spacing: 8) {
                SourceCard(
                    title: item.shortName,
                    size: item.frame.size,
                    icon: nil,
                    symbol: SourceMode.screen.symbol,
                    selected: model.capture.mode == .screen && model.selectedDisplay?.id == item.id,
                    large: true,
                    compact: true,
                    filter: { SCContentFilter(display: item.display, excludingApplications: catalog.excluded, exceptingWindows: []) }
                ) {
                    selectDisplay(item)
                }
                .id("picker-display-\(item.id)")
                Text(L.t("点击画面选定并关闭", "Click a display to select"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.muted)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(catalog.displays) { item in
                        SourceCard(
                            title: item.shortName,
                            size: item.frame.size,
                            icon: nil,
                            symbol: SourceMode.screen.symbol,
                            selected: model.capture.mode == .screen && model.selectedDisplay?.id == item.id,
                            large: false,
                            compact: true,
                            filter: { SCContentFilter(display: item.display, excludingApplications: catalog.excluded, exceptingWindows: []) }
                        ) {
                            selectDisplay(item)
                        }
                        .id("picker-display-\(item.id)")
                    }
                }
                .padding(2)
            }
        }
    }

    @ViewBuilder private var windowGrid: some View {
        if catalog.windows.isEmpty {
            emptyState(L.t("没有可录制的桌面窗口", "No recordable windows found"))
        } else {
            VStack(spacing: 8) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(catalog.windows) { item in
                            SourceCard(
                                title: item.label,
                                size: item.frame.size,
                                icon: CaptureCatalog.icon(for: item.pid),
                                symbol: SourceMode.window.symbol,
                                selected: model.capture.mode == .window && model.selectedWindow?.id == item.id,
                                large: false,
                                compact: true,
                                filter: { SCContentFilter(desktopIndependentWindow: item.window) }
                            ) {
                                selectWindow(item)
                            }
                            .id("picker-window-\(item.id)")
                        }
                    }
                    .padding(2)
                }
                HStack {
                    Text(L.isEnglish
                         ? "\(catalog.windows.count) \(catalog.windows.count == 1 ? "window" : "windows") · Click to select"
                         : "共 \(catalog.windows.count) 个窗口 · 点击选定")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder private var regionPreview: some View {
        if let display = model.selectedDisplay {
            VStack(spacing: 10) {
                if catalog.displays.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(catalog.displays) { item in
                            let active = item.id == display.id
                            Button {
                                model.capture.displayID = item.id
                                model.capture.region = nil
                            } label: {
                                Text(item.shortName)
                                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                    .padding(.horizontal, 10).frame(height: 26)
                                    .background(active ? Theme.orange.opacity(0.22) : .white.opacity(0.06), in: Capsule())
                                    .overlay(Capsule().strokeBorder(active ? Theme.orange : .clear, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                }
                SourceCard(
                    title: model.capture.region.map {
                        L.t("已框选区域（\(Int($0.width)) × \(Int($0.height))）", "Selected Area (\(Int($0.width)) × \(Int($0.height)))")
                    } ?? display.shortName,
                    size: display.frame.size,
                    icon: nil,
                    symbol: SourceMode.region.symbol,
                    selected: model.capture.region != nil,
                    large: true,
                    compact: true,
                    highlightRegion: model.capture.region,
                    filter: { SCContentFilter(display: display.display, excludingApplications: catalog.excluded, exceptingWindows: []) }
                ) {
                    model.pickRegion(returnToFloatingBar: true)
                }
                .id("picker-region-\(display.id)")
                HStack(spacing: 10) {
                    Button(model.capture.region == nil ? L.t("框选录制区域", "Select Area") : L.t("重新框选", "Reselect Area")) {
                        model.pickRegion(returnToFloatingBar: true)
                    }
                    .buttonStyle(StudioButton(highlighted: true, height: 34, radius: 10))
                    if model.capture.region != nil {
                        Button(L.t("完成", "Done")) { close() }
                            .buttonStyle(StudioButton(height: 34, radius: 10))
                    }
                }
            }
        } else {
            emptyState(L.t("没有检测到可用显示器", "No displays found"))
        }
    }

    private func emptyState(_ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: mode.symbol).font(.system(size: 32)).foregroundStyle(Theme.muted)
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.muted)
            Button(L.t("刷新预览", "Refresh")) { Task { await catalog.reload() } }
                .buttonStyle(StudioButton(height: 32))
        }
    }

    private func selectDisplay(_ item: CaptureCatalog.DisplayOption) {
        model.capture.mode = .screen
        model.capture.displayID = item.id
        model.capture.region = nil
        SourceHighlightOverlay.flash(quartzRect: item.frame, isScreen: true)
        close()
    }

    private func selectWindow(_ item: CaptureCatalog.WindowOption) {
        model.capture.mode = .window
        model.capture.windowID = item.id
        SourceHighlightOverlay.flash(quartzRect: item.frame, isScreen: false)
        close()
    }
}

private struct RecordingControls: View {
    @ObservedObject var recorder: ScreenRecorder
    @ObservedObject private var l10n = L10n.shared
    let cancel: () -> Void
    let hideBar: () -> Void
    var onDragMoved: () -> Void = {}

    var body: some View {
        Group {
            if case .countdown(let seconds) = recorder.phase {
                VStack(spacing: 6) {
                    Text("\(seconds)").font(.system(size: 62, weight: .bold, design: .rounded))
                        .contentTransition(.numericText(countsDown: true))
                    Button(L.t("取消", "Cancel"), action: recorder.cancelPending).buttonStyle(StudioButton(plain: true))
                }.frame(width: 142, height: 142)
            } else {
                HStack(spacing: 10) {
                    ZStack {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.muted.opacity(0.75))
                            .allowsHitTesting(false)
                        HUDDragArea(capsuleClip: false, showHandCursor: true, tip: L.t("拖动调整位置", "Drag to move"),
                                    onMoved: onDragMoved, onDragEnd: onDragMoved)
                    }
                    .frame(width: 20, height: 32)
                    switch recorder.phase {
                    case .recording:
                        ZStack {
                            HStack(spacing: 8) {
                                Circle().fill(Theme.orange).frame(width: 9, height: 9)
                                if let start = recorder.startedAt {
                                    TimelineView(.periodic(from: start, by: 1)) { context in
                                        let elapsed = max(0, Int(context.date.timeIntervalSince(start)))
                                        Text(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
                                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                                            .frame(width: 48, alignment: .leading)
                                    }
                                }
                            }
                            .allowsHitTesting(false)
                            HUDDragArea(capsuleClip: false, showHandCursor: true, tip: L.t("拖动调整位置", "Drag to move"),
                                        onMoved: onDragMoved, onDragEnd: onDragMoved)
                        }
                        .frame(width: 65, height: 32)
                        Button(action: recorder.stop) { Label(L.t("停止并编辑", "Stop & Edit"), systemImage: "stop.fill") }
                            .buttonStyle(StudioButton(highlighted: true, height: 32, radius: 16))
                        SymbolButton(icon: "eye.slash", title: L.t("隐藏浮条（顶部状态栏可停止）", "Hide Bar (Stop from Menu Bar)"), action: hideBar)
                        SymbolButton(icon: "xmark", title: L.t("取消录制（保留原片）", "Cancel (Keep Video)"), action: cancel)
                    case .preparing:
                        ProgressView().controlSize(.small)
                        Text(L.t("准备中…", "Preparing…"))
                        Button(L.t("取消", "Cancel"), action: recorder.cancelPending).buttonStyle(StudioButton(plain: true))
                    default:
                        ProgressView().controlSize(.small)
                        Text(L.t("保存中…", "Saving…"))
                    }
                }
                .padding(.horizontal, 12).frame(height: 48)
            }
        }
        .fixedSize()
        .background(Theme.control, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16)).allowsHitTesting(false))
        .contentShape(Capsule())
        .foregroundStyle(Theme.text).preferredColorScheme(.dark)
    }
}
