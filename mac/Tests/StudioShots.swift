import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// 只截取测试进程自己的窗口。录制来源是真正在播放示例的独立窗口，避免把个人桌面写进截图。
@main
@MainActor
enum StudioShots {
    static let folder: URL = {
        let dir = ProcessInfo.processInfo.environment["STUDIO_SHOTS_DIR"] ?? ".build/ui-shots"
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(dir)
    }()
    static let demo = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("examples/demo")
    static let bounds = CGRect(x: 64, y: 50, width: 1280, height: 800)

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.applicationIconImage = NSImage(contentsOfFile: ".build/mac-work/AppIcon.icns")
        app.appearance = NSAppearance(named: .darkAqua)
        Task { @MainActor in
            do {
                try await run()
                exit(0)
            } catch {
                print("截图失败：", error)
                exit(1)
            }
        }
        app.run()
    }

    private static func windowSource(_ window: NSWindow) async throws -> SCWindow {
        let content = try await SCShareableContent.currentProcess
        guard let source = content.windows.first(where: { $0.windowID == window.windowNumber }) else {
            throw StudioError(message: "未找到测试窗口")
        }
        return source
    }

    static func capture(_ window: NSWindow, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(580))
        let source = try await windowSource(window)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(bounds.width * 2)
        configuration.height = Int(bounds.height * 2)
        configuration.ignoreShadowsSingleWindow = true
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: source),
                                                                configuration: configuration)
        let url = folder.appendingPathComponent(name + ".png")
        guard let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw StudioError(message: "无法创建图片")
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw StudioError(message: "无法保存图片") }
        print(name, image.width, image.height)
    }

    static func run() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = AppModel()
        let demoWindow = NSWindow(contentRect: CGRect(x: 20, y: 90, width: 960, height: 540),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        demoWindow.title = "工作台演示"
        let demoPlayer = AVPlayer(url: demo.appendingPathComponent("screen.mp4"))
        let sourceView = NSView()
        sourceView.wantsLayer = true
        sourceView.layer = AVPlayerLayer(player: demoPlayer)
        demoWindow.contentView = sourceView
        demoWindow.orderFrontRegardless()
        demoPlayer.play()
        try await Task.sleep(for: .milliseconds(450))
        let movieWindow = try await windowSource(demoWindow)
        model.catalog.loadedOnce = true
        model.catalog.windows = [.init(id: movieWindow.windowID, appName: "metal-rec", title: demoWindow.title,
                                       frame: movieWindow.frame, pid: getpid(), window: movieWindow)]
        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.setFrame(bounds, display: false)
        window.contentView = NSHostingView(rootView: CaptureStudioView(model: model, catalog: model.catalog, initialMode: .window)
            .foregroundStyle(Theme.text).preferredColorScheme(.dark).ignoresSafeArea())
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await capture(window, "01_capture_hud")
        demoPlayer.pause()
        demoWindow.orderOut(nil)
        guard model.openProject(demo.appendingPathComponent("project.json")) else {
            throw StudioError(message: "示例工程加载失败")
        }
        window.contentView = NSHostingView(rootView: RootView(model: model).ignoresSafeArea())
        for _ in 0..<100 where model.plan.frames.isEmpty { try await Task.sleep(for: .milliseconds(40)) }
        guard !model.plan.automatic.isEmpty else { throw StudioError(message: "自动放大轨迹为空") }
        model.playback.seek(7.6)
        try await capture(window, "02_editor_overview")
        model.tab = .motion
        model.playback.seek(1.4)
        try await capture(window, "03_editor_zoom_tab")
        let frame = model.plan.frame(at: model.playback.position)
        print("1.40 秒的倍率", frame.scale, "点击后毫秒数", frame.click_age_ms)
        guard frame.scale > 1, frame.click_age_ms == 0 else { throw StudioError(message: "点击和运镜未对齐") }
        model.beginExport()
        try await capture(window, "04_export_sheet")
        model.showExport = false
        var ticks = 0
        let observer = model.playback.$position.dropFirst().sink { _ in ticks += 1 }
        sendKey(49, " ", to: window)
        try await Task.sleep(for: .seconds(2))
        sendKey(49, " ", to: window)
        guard !model.playback.playing else { throw StudioError(message: "空格键没有暂停播放") }
        observer.cancel()
        print("两秒内播放时钟更新", ticks, "次，当前源时间", model.playback.position)
        guard ticks >= 90, model.playback.position > 3.1 else { throw StudioError(message: "预览未正常播放") }
        try await exerciseTimeline(window: window, model: model)

        if let clip = ProcessInfo.processInfo.environment["STUDIO_60FPS_TEST"] {
            try await exercisePlayback(window, url: URL(fileURLWithPath: clip))
        }
        if ProcessInfo.processInfo.environment["STUDIO_RECORD_TEST"] == "1" {
            demoWindow.orderFrontRegardless()
            await demoPlayer.seek(to: .zero)
            demoPlayer.play()
            try await exerciseRecording(window: window, model: model)
        }
    }

    static func sendKey(_ code: UInt16, _ characters: String, to window: NSWindow) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                           isARepeat: false, keyCode: code) else { return }
        NSApp.sendEvent(event)
    }

    static func exerciseTimeline(window: NSWindow, model: AppModel) async throws {
        func drag(_ start: Double, to end: Double, y: Double) async throws {
            for step in 0...6 {
                let x = start + (end - start) * Double(step) / 6
                let event = NSEvent.mouseEvent(with: step == 0 ? .leftMouseDown : step == 6 ? .leftMouseUp : .leftMouseDragged,
                                               location: CGPoint(x: x, y: bounds.height - y), modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: step, clickCount: 1, pressure: 1)!
                NSApp.sendEvent(event)
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        try await drag(200, to: 530, y: 645)
        print("拖动时间尺", model.playback.position)
        guard (3.5...4.4).contains(model.playback.position) else { throw StudioError(message: "时间尺未响应拖动") }
        try await drag(101, to: 203, y: 683)
        print("左侧裁切", model.project!.start)
        guard model.project!.start > 0.6 else { throw StudioError(message: "裁切手柄未响应拖动") }
        model.undo()
        try await drag(755, to: 710, y: 730)
        print("移动手动放大", model.focus?.start ?? -1)
        guard let focus = model.focus, focus.start < 5.6 else { throw StudioError(message: "放大片段移动失败") }
        model.undo()
        try await drag(131, to: 176, y: 768)
        print("字幕左侧裁切", model.caption?.start ?? -1)
        guard let caption = model.caption, caption.start > 0.5 else { throw StudioError(message: "字幕片段改时长失败") }
        model.undo()
        model.playback.seek(2.8)
        sendKey(6, "z", to: window)
        try await Task.sleep(for: .milliseconds(150))
        guard model.focus != nil else { throw StudioError(message: "Z 快捷键未添加放大") }
        try await drag(345, to: 345, y: 250)
        guard let point = model.focus, point.x < 0.48 else { throw StudioError(message: "点击画面设置焦点失败") }
        model.undo()
        precondition(model.focus?.x == 0.5)
        model.redo()
        precondition(model.focus?.x == point.x)
        sendKey(51, "\u{7f}", to: window)
        precondition(model.focus == nil)
        model.addBlock(caption: true)
        precondition(model.caption != nil)
        model.removeSelection()
        precondition(model.project?.captions.count == 3)
        print("焦点、字幕、快捷键、撤销与重做通过")
    }

    static func exercisePlayback(_ window: NSWindow, url: URL) async throws {
        let model = AppModel()
        var project = try StudioProject.load(from: demo.appendingPathComponent("project.json"))
        project.inputURL = url
        project.audio = true
        project.fps = 60
        let file = folder.deletingLastPathComponent().appendingPathComponent("playback-test.json")
        try project.save(to: file)
        model.openProject(file)
        window.contentView = NSHostingView(rootView: RootView(model: model).ignoresSafeArea())
        let playback = model.playback
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        playback.video.currentItem?.add(output)
        try await Task.sleep(for: .milliseconds(750))
        guard model.sourceFPS == 60, !playback.video.isMuted, playback.video.currentItem?.status == .readyToPlay
        else { throw StudioError(message: "需要 60 fps 测试片") }
        playback.toggle()
        try await Task.sleep(for: .milliseconds(350))
        let start = playback.position
        var frames = Set<Int64>()
        let token = playback.$position.dropFirst().sink { seconds in
            let time = CMTime(seconds: seconds, preferredTimescale: 60000)
            var displayTime = CMTime.invalid
            if output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &displayTime) != nil, displayTime.isNumeric {
                frames.insert(displayTime.value)
            }
        }
        try await Task.sleep(for: .seconds(3))
        token.cancel()
        playback.pause()
        let elapsed = playback.position - start
        print("60 fps 视频，源时间推进", elapsed, "秒，采样到", frames.count, "个独立视频帧，画中画偏差", abs(playback.camera.currentTime().seconds - playback.position))
        guard frames.count > 145, elapsed > 2.9 else { throw StudioError(message: "60 fps 视频播放异常") }
    }

    static func captureWindow(_ window: NSWindow, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(550))
        let src = try await windowSource(window)
        let cfg = SCStreamConfiguration()
        cfg.width = Int(window.frame.width * 2)
        cfg.height = Int(window.frame.height * 2)
        cfg.ignoreShadowsSingleWindow = true
        cfg.showsCursor = false
        let img = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: src), configuration: cfg
        )
        guard let dest = CGImageDestinationCreateWithURL(
            folder.appendingPathComponent(name + ".png") as CFURL, "public.png" as CFString, 1, nil
        ) else { throw StudioError(message: "无法创建截图 \(name)") }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest) else { throw StudioError(message: "无法保存截图 \(name)") }
        print(name, img.width, img.height)
    }

    static func sendClick(at localPoint: CGPoint, in window: NSWindow) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let ev = NSEvent.mouseEvent(
                with: type,
                location: localPoint,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            )!
            NSApp.sendEvent(ev)
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    static func dragWindow(window: NSWindow, localStart: CGPoint, delta: CGPoint) async throws {
        let screenStart = window.convertPoint(toScreen: localStart)
        let steps = 8
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let screenPos = CGPoint(x: screenStart.x + delta.x * t, y: screenStart.y + delta.y * t)
            let localPos = window.convertPoint(fromScreen: screenPos)
            let type: NSEvent.EventType = step == 0 ? .leftMouseDown : (step == steps ? .leftMouseUp : .leftMouseDragged)
            let ev = NSEvent.mouseEvent(
                with: type,
                location: localPos,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: step,
                clickCount: 1,
                pressure: step == steps ? 0 : 1
            )!
            NSApp.sendEvent(ev)
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    static func exerciseRecording(window: NSWindow, model: AppModel) async throws {
        let recorder = AppModel()
        recorder.catalog.loadedOnce = true
        recorder.catalog.needsPermission = false
        recorder.catalog.errorMessage = nil
        recorder.catalog.windows = model.catalog.windows
        recorder.capture.mode = .window
        recorder.showFloatingLaunchBar()
        try await Task.sleep(for: .milliseconds(350))
        let launchBar = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue == "launch" }
        let launchFrame = launchBar?.frame ?? .zero
        let launchUnder = NSWindow.windowNumber(at: CGPoint(x: launchFrame.midX, y: launchFrame.minY - 1), belowWindowWithWindowNumber: 0)
        let launchCorner = NSWindow.windowNumber(at: CGPoint(x: launchFrame.minX + 1, y: launchFrame.minY + 1), belowWindowWithWindowNumber: 0)
        print("录制前浮条窗口", launchFrame, "下方 1 点拦截", launchBar?.windowNumber == launchUnder,
              "透明圆角拦截", launchBar?.windowNumber == launchCorner)
        guard let launchBar, launchFrame.height > 40, launchFrame.height <= 60,
              launchBar.windowNumber != launchUnder, launchBar.windowNumber != launchCorner else {
            throw StudioError(message: "录制前桌面悬浮条尺寸或点击穿透检查未通过")
        }
        try await captureWindow(launchBar, "05_floating_launch_bar")

        // 1. 真鼠标拖动左侧 ≡ 手柄
        let beforeDrag = launchBar.frame.origin
        try await dragWindow(window: launchBar, localStart: CGPoint(x: 22, y: launchFrame.height / 2), delta: CGPoint(x: 130, y: 90))
        let afterHandleDrag = launchBar.frame.origin
        print("拖动浮条手柄位移", afterHandleDrag.x - beforeDrag.x, afterHandleDrag.y - beforeDrag.y)
        guard afterHandleDrag.x - beforeDrag.x > 100, afterHandleDrag.y - beforeDrag.y > 70 else {
            throw StudioError(message: "录制前浮条左侧手柄无法拖动")
        }

        // 2. 隐藏后再呼出应恢复上次拖动的位置
        recorder.hideFloatingLaunchBar()
        try await Task.sleep(for: .milliseconds(120))
        recorder.showFloatingLaunchBar()
        try await Task.sleep(for: .milliseconds(200))
        guard let restoredBar = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue == "launch" }) else {
            throw StudioError(message: "重新呼出浮条失败")
        }
        print("重开浮条位置差", abs(restoredBar.frame.midX - (afterHandleDrag.x + launchFrame.width / 2)),
              abs(restoredBar.frame.minY - afterHandleDrag.y))
        guard abs(restoredBar.frame.minY - afterHandleDrag.y) < 3 else {
            throw StudioError(message: "浮条未记住拖动后的位置")
        }

        // 3. 真鼠标点击选源按钮弹出实时缩略图预览面板
        try await sendClick(at: CGPoint(x: 92, y: restoredBar.frame.height / 2), in: restoredBar)
        try await Task.sleep(for: .milliseconds(350))
        guard recorder.sourcePickerVisible,
              let picker = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue == "source-picker" }) else {
            throw StudioError(message: "点击浮条选源按钮未弹出缩略图预览面板")
        }
        print("选源预览面板", picker.frame, "浮条顶部", restoredBar.frame.maxY)
        guard picker.frame.width >= 400, picker.frame.height >= 220 else {
            throw StudioError(message: "选源预览面板尺寸异常")
        }
        try await captureWindow(picker, "06_source_picker_popover")

        // 4. 选源面板打开时拖动浮条，面板应同步跟随移动
        let pickerBefore = picker.frame.origin
        try await dragWindow(window: restoredBar, localStart: CGPoint(x: 22, y: restoredBar.frame.height / 2), delta: CGPoint(x: -60, y: 30))
        let pickerAfter = picker.frame.origin
        print("浮条拖动时选源面板跟随位移", pickerAfter.x - pickerBefore.x, pickerAfter.y - pickerBefore.y)
        guard abs((pickerAfter.x - pickerBefore.x) + 60) < 12, abs((pickerAfter.y - pickerBefore.y) - 30) < 12 else {
            throw StudioError(message: "拖动浮条时选源面板未同步跟随")
        }

        // 4.5 真鼠标拖动浮条第 1 条分隔线区也应可移动
        let beforeBlankDrag = restoredBar.frame.origin
        try await dragWindow(window: restoredBar, localStart: CGPoint(x: 175, y: restoredBar.frame.height / 2), delta: CGPoint(x: 40, y: -20))
        let afterBlankDrag = restoredBar.frame.origin
        print("拖动浮条分隔区位移", afterBlankDrag.x - beforeBlankDrag.x, afterBlankDrag.y - beforeBlankDrag.y)
        guard afterBlankDrag.x - beforeBlankDrag.x > 25 else {
            throw StudioError(message: "拖动浮条分隔区域未生效")
        }

        // 4.8 真鼠标点击选源弹窗顶部三段 Tab（整个屏幕 / 自选区域 / 单个窗口）
        func clickTab(_ fraction: CGFloat) async throws {
            let segWidth = picker.frame.width - 104
            let x = 14 + segWidth * fraction
            let y = picker.frame.height - 29
            try await sendClick(at: CGPoint(x: x, y: y), in: picker)
            try await Task.sleep(for: .milliseconds(220))
        }
        try await clickTab(0.16)
        guard recorder.capture.mode == .screen else { throw StudioError(message: "点击整个屏幕 Tab 未切换") }
        try await clickTab(0.84)
        guard recorder.capture.mode == .region else { throw StudioError(message: "点击自选区域 Tab 未切换") }
        try await clickTab(0.50)
        guard recorder.capture.mode == .window else { throw StudioError(message: "点击单个窗口 Tab 未切换") }

        // 5. 真鼠标点击预览面板中的窗口卡片，自动选定并关闭预览面板
        try await sendClick(at: CGPoint(x: 150, y: picker.frame.height - 150), in: picker)
        try await Task.sleep(for: .milliseconds(250))
        guard !recorder.sourcePickerVisible, recorder.capture.mode == .window,
              recorder.capture.windowID == model.catalog.windows[0].id else {
            throw StudioError(message: "点击选源预览卡片未选中窗口或未关闭面板")
        }

        // 6. 未授权时点浮条「开始录制」应自动弹出权限引导面板（绝不静默失败），且 Esc 可关闭
        let savedWindows = recorder.catalog.windows
        recorder.catalog.windows = []
        recorder.catalog.displays = []
        recorder.catalog.needsPermission = true
        recorder.catalog.errorMessage = L.t(
            "开启「屏幕录制」权限后，即可实时预览画面并开始 60 fps 录屏。",
            "Allow Screen Recording access to preview displays and record at 60 fps."
        )
        recorder.startCurrentCapture(fromFloatingBar: true)
        try await Task.sleep(for: .milliseconds(450))
        guard recorder.sourcePickerVisible,
              let permPicker = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue == "source-picker" }) else {
            throw StudioError(message: "未授权时从浮条点开始录制静默失败，未弹出权限引导")
        }
        try await captureWindow(permPicker, "07_source_picker_permission")
        sendKey(53, "\u{1b}", to: permPicker)
        try await Task.sleep(for: .milliseconds(180))
        guard !recorder.sourcePickerVisible else {
            throw StudioError(message: "按 Esc 未关闭选源/权限预览面板")
        }

        // 7. 恢复正常状态，真鼠标点击麦克风、系统声音与关闭按钮
        recorder.catalog.needsPermission = false
        recorder.catalog.errorMessage = nil
        recorder.catalog.windows = savedWindows
        try await Task.sleep(for: .milliseconds(200))
        let micBefore = recorder.capture.microphone
        let sysBefore = recorder.capture.systemAudio
        // 点麦克风图标与系统声音图标
        try await sendClick(at: CGPoint(x: 204, y: restoredBar.frame.height / 2), in: restoredBar)
        try await sendClick(at: CGPoint(x: 268, y: restoredBar.frame.height / 2), in: restoredBar)
        print("浮条音频开关切换", micBefore, "->", recorder.capture.microphone, "|", sysBefore, "->", recorder.capture.systemAudio)
        guard recorder.capture.microphone != micBefore, recorder.capture.systemAudio != sysBefore else {
            throw StudioError(message: "浮条麦克风或系统声音按钮点击未生效")
        }
        // 点最右侧 × 隐藏浮条
        try await sendClick(at: CGPoint(x: restoredBar.frame.width - 24, y: restoredBar.frame.height / 2), in: restoredBar)
        try await Task.sleep(for: .milliseconds(180))
        guard !recorder.floatingBarVisible else {
            throw StudioError(message: "点击浮条关闭按钮未隐藏浮条")
        }
        print("录制前浮条全控件拖拽与点击实测通过")

        let target = CaptureTarget.window(model.catalog.windows[0])
        let dir = folder.deletingLastPathComponent().appendingPathComponent("test-recordings")
        let request = RecordingRequest(target: target, systemAudio: false, microphone: false,
                                       fps: 60, outputFolder: dir)
        recorder.record(request, countdown: 1)
        for _ in 0..<100 where !recorder.recorder.isRecording {
            try await Task.sleep(for: .milliseconds(60))
        }
        try await Task.sleep(for: .milliseconds(800))
        let bar = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue == "record" }
        let actual = bar?.frame ?? .zero
        let under = NSWindow.windowNumber(at: CGPoint(x: actual.midX, y: actual.minY - 1), belowWindowWithWindowNumber: 0)
        let corner = NSWindow.windowNumber(at: CGPoint(x: actual.minX + 1, y: actual.minY + 1), belowWindowWithWindowNumber: 0)
        print("透明圆角是否拦截点击", bar?.windowNumber == corner)
        print("浮条窗口", actual, "下方 1 点是否仍拦截点击", bar?.windowNumber == under)
        guard let bar else { throw StudioError(message: "未找到录制中控制条") }
        let recBeforeDrag = bar.frame.origin
        try await dragWindow(window: bar, localStart: CGPoint(x: 20, y: actual.height / 2), delta: CGPoint(x: 80, y: 60))
        let recAfterDrag = bar.frame.origin
        print("录制中浮条拖动位移", recAfterDrag.x - recBeforeDrag.x, recAfterDrag.y - recBeforeDrag.y)
        guard recAfterDrag.x - recBeforeDrag.x > 60, recAfterDrag.y - recBeforeDrag.y > 40 else {
            throw StudioError(message: "录制中浮条左侧手柄无法拖动")
        }
        window.isReleasedWhenClosed = false
        window.close()
        try await Task.sleep(for: .milliseconds(200))
        guard recorder.recorder.isRecording else { throw StudioError(message: recorder.alert ?? "关闭窗口后录制中断") }
        recorder.recorder.stop()
        for _ in 0..<120 where recorder.recorder.isActive { try await Task.sleep(for: .milliseconds(100)) }
        guard recorder.recorder.lastResult != nil, actual.height == 48,
              bar.windowNumber != under, bar.windowNumber != corner else { throw StudioError(message: recorder.alert ?? "录制控制条未通过检查") }
        print("录制测试通过", recorder.recorder.lastResult!.videoURL.path)
    }
}
