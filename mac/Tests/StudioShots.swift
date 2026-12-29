import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// 只截取测试进程自己的窗口。录制来源是真正在播放示例的独立窗口，避免把个人桌面写进截图。
@main
@MainActor
enum StudioShots {
    static let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/ui-shots")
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
        try await drag(93, to: 195, y: 683)
        print("左侧裁切", model.project!.start)
        guard model.project!.start > 0.6 else { throw StudioError(message: "裁切手柄未响应拖动") }
        model.undo()
        try await drag(749, to: 704, y: 730)
        print("移动手动放大", model.focus?.start ?? -1)
        guard let focus = model.focus, focus.start < 5.6 else { throw StudioError(message: "放大片段移动失败") }
        model.undo()
        try await drag(123, to: 168, y: 768)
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

    static func exerciseRecording(window: NSWindow, model: AppModel) async throws {
        let recorder = AppModel()
        recorder.catalog.loadedOnce = true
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
        if let src = try? await windowSource(launchBar) {
            let cfg = SCStreamConfiguration()
            cfg.width = Int(launchFrame.width * 2)
            cfg.height = Int(launchFrame.height * 2)
            cfg.ignoreShadowsSingleWindow = true
            cfg.showsCursor = false
            if let img = try? await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: src), configuration: cfg
            ), let dest = CGImageDestinationCreateWithURL(
                folder.appendingPathComponent("05_floating_launch_bar.png") as CFURL, "public.png" as CFString, 1, nil
            ) {
                CGImageDestinationAddImage(dest, img, nil)
                CGImageDestinationFinalize(dest)
                print("05_floating_launch_bar", img.width, img.height)
            }
        }
        recorder.hideFloatingLaunchBar()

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
        window.isReleasedWhenClosed = false
        window.close()
        try await Task.sleep(for: .milliseconds(200))
        guard recorder.recorder.isRecording else { throw StudioError(message: recorder.alert ?? "关闭窗口后录制中断") }
        recorder.recorder.stop()
        for _ in 0..<120 where recorder.recorder.isActive { try await Task.sleep(for: .milliseconds(100)) }
        guard recorder.recorder.lastResult != nil, actual.height == 48,
              bar?.windowNumber != under, bar?.windowNumber != corner else { throw StudioError(message: recorder.alert ?? "录制控制条未通过检查") }
        print("录制测试通过", recorder.recorder.lastResult!.videoURL.path)
    }
}
