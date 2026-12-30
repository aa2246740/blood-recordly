import CoreGraphics
import Foundation

/// 不启动界面、不申请权限的自检。覆盖工程读写、轨迹、运镜公式与 CLI 参数。
enum Check {
    static var failed = 0
    static func eq<T: Equatable>(_ name: String, _ got: T, _ want: T) {
        if got == want { print("  ok  \(name)") }
        else { failed += 1; print("  FAIL \(name)\n       got \(got)\n       want \(want)") }
    }
    static func truth(_ name: String, _ ok: Bool, _ detail: String = "") {
        if ok { print("  ok  \(name)") }
        else { failed += 1; print("  FAIL \(name) \(detail)") }
    }
}

func testRecordingPhase() {
    print("关闭主窗口时保护录制")
    Check.truth("空闲时可退出", !RecordingPhase.idle.isActive)
    Check.truth("准备期间保留控制入口", RecordingPhase.preparing.isActive)
    Check.truth("倒计时期间保留取消入口", RecordingPhase.countdown(3).isActive)
    Check.truth("录制中关窗仍能停止", RecordingPhase.recording.isActive)
    Check.truth("写入文件时阻止退出", RecordingPhase.finishing.isActive)
    Check.truth("录制失败后解除退出保护", !RecordingPhase.failed("测试错误").isActive)
}

func testProjectRoundTrip() throws {
    print("工程读写")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sj-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let video = dir.appendingPathComponent("sample.mp4")
    try Data("not-a-video".utf8).write(to: video)
    var p = StudioProject(inputURL: video)
    p.traceURL = dir.appendingPathComponent("trace.csv")
    p.webcamURL = URL(fileURLWithPath: "/tmp/cam.mov")
    p.start = 0.5
    p.end = 0
    p.speed = 9
    p.fps = 0
    p.width = 1921
    p.zoom = 175
    p.padding = 32
    p.radius = 20
    p.smoothing = 65
    p.manual = [ManualFocus(start: 2.25, end: 1, x: 2, y: -1), ManualFocus(start: 1, end: 2.25, x: 0.3, y: 0.7)]
    p.captions = [Caption(start: 0.5, end: 2, text: "打开菜单")]
    p.extraJSON = try JSONSerialization.data(withJSONObject: ["note": "保留"])
    p.normalize()
    Check.eq("速度钳制", p.speed, 4)
    Check.eq("帧率钳制", p.fps, 1)
    Check.eq("宽度取偶", p.width, 1920)
    Check.eq("无效手动区间丢弃", p.manual.count, 1)
    Check.eq("手动焦点钳制", p.manual[0].x, 0.3)
    let legacy = try StudioProject.decode(Data(#"{"input":"sample.mp4"}"#.utf8), baseDirectory: dir)
    Check.eq("旧工程默认连续跟镜", legacy.cameraMode, .recordly)
    p.cameraMode = .classic
    let file = dir.appendingPathComponent("工程.duojing")
    try p.save(to: file)
    let loaded = try StudioProject.load(from: file)
    Check.eq("运镜模式往返", loaded.cameraMode, .classic)
    Check.eq("相对视频路径", loaded.inputURL.path, video.standardizedFileURL.path)
    Check.eq("绝对摄像头路径", loaded.webcamURL?.path, "/tmp/cam.mov")
    Check.eq("字幕往返", loaded.captions.first?.text, "打开菜单")
    Check.eq("额外字段", String(decoding: loaded.extraJSON, as: UTF8.self).contains("保留"), true)
    let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
    Check.truth("相对路径写盘", text.contains("\"input\" : \"sample.mp4\""), text)
    Check.truth("绝对路径写盘", text.contains("/tmp/cam.mov"))

    do {
        _ = try StudioProject.decode(Data("{}".utf8), baseDirectory: dir)
        Check.truth("缺少 input 应失败", false)
    } catch is ProjectError {
        Check.truth("缺少 input 应失败", true)
    }
}

func testStudioCanvas() throws {
    let base = URL(fileURLWithPath: "/sample", isDirectory: true)
    let legacy = try StudioProject.decode(Data(#"{"input":"clip.mp4","webcam":"camera.mov"}"#.utf8), baseDirectory: base)
    Check.truth("旧工程默认显示画中画", legacy.activeWebcam != nil)
    Check.eq("旧工程未写阴影默认 0", legacy.shadow, 0)
    let source = CGSize(width: 1280, height: 720)
    Check.eq("原比例沿用源尺寸", legacy.canvasSize(source: source), source)
    var retinaPortrait = StudioProject(inputURL: base.appendingPathComponent("clip.mp4"))
    retinaPortrait.canvasAspect = 9.0 / 16
    retinaPortrait.width = 0
    Check.eq("视网膜竖屏自动限高防硬编越界", retinaPortrait.canvasSize(source: CGSize(width: 2880, height: 1800)), CGSize(width: 1620, height: 2880))
    Check.eq("超宽源竖屏长边封顶 4096", retinaPortrait.canvasSize(source: CGSize(width: 5120, height: 2880)), CGSize(width: 2304, height: 4096))
    var edited = legacy
    edited.canvasAspect = 9.0 / 16
    edited.width = edited.presetWidths(source: source)[1]
    edited.webcamEnabled = false
    edited.wallpaperURL = base.appendingPathComponent("studio.jpg")
    edited.shadow = 72
    let output = edited.canvasSize(source: source)
    Check.eq("竖屏 1080p", output, CGSize(width: 1080, height: 1920))
    let border = edited.videoInset(canvas: output, source: source)
    Check.eq("竖屏保留源画面比例", (output.width - 2 * border.width) / (output.height - 2 * border.height), 16.0 / 9)
    let reopened = try StudioProject.decode(edited.encoded(relativeTo: base), baseDirectory: base)
    Check.eq("背景图相对路径往返", reopened.wallpaperURL, edited.wallpaperURL)
    Check.eq("阴影设置往返", reopened.shadow, 72)
    Check.eq("画布比例往返", reopened.canvasAspect, edited.canvasAspect)
    Check.truth("隐藏画中画仍保留视频路径", reopened.activeWebcam == nil && reopened.webcamURL == legacy.webcamURL)
}

func testTrace() throws {
    print("轨迹")
    let csv = "time_ms,x,y,click\n0,0.1,0.2,0\n10,0.5,1.4,1\n5,0,0,0\n"
    let rows = try TraceCSV.parse(csv)
    Check.eq("行数", rows.count, 3)
    Check.eq("越界 y 钳制", rows[1].y, 1)
    Check.eq("时间不回退", rows[2].timeMs, 10)
    Check.eq("点击", rows[1].click, true)
    let again = try TraceCSV.parse(TraceCSV.serialize(rows))
    Check.eq("序列化往返", again, rows)

    let raw: [TraceBuilder.RawSample] = [
        .init(host: 9.5, x: 0.2, y: 0.3, click: true),
        .init(host: 10.0, x: 0.4, y: 0.5, click: false),
        .init(host: 10.25, x: 0.6, y: 0.7, click: true),
        .init(host: 12.5, x: 0.9, y: 0.1, click: false),
    ]
    let built = TraceBuilder.build(raw, videoStart: 10, duration: 1.2)
    Check.eq("首点来自开始前", built.first?.x, 0.2)
    Check.eq("开始前点击丢弃", built.first?.click, false)
    Check.eq("250ms 点击", built.contains { $0.timeMs == 250 && $0.click }, true)
    Check.truth("超出时长被截断", !built.contains { $0.timeMs > 1200 })

    let (w, h) = CaptureGeometry.pixelSize(points: CGSize(width: 800, height: 500), scale: 2, maxLongSide: 1280)
    Check.eq("像素宽", w, 1280)
    Check.eq("像素高偶数", h % 2, 0)
    let n = CaptureGeometry.normalize(point: CGPoint(x: 150, y: 40), in: CGRect(x: 100, y: 20, width: 200, height: 100))
    Check.eq("归一化 x", n.x, 0.25)
    Check.eq("归一化 y", n.y, 0.2)
}

func testProjectLimits() throws {
    print("异常工程数值")
    let input = """
    {"input":"v.mp4","fps":1e300,"width":-1e300,"padding":1e18,"start":1e20,
     "manual":[{"start":1,"end":1e20}],"captions":[{"start":0,"end":1e20,"text":"字幕"}]}
    """
    let p = try StudioProject.decode(Data(input.utf8), baseDirectory: FileManager.default.temporaryDirectory)
    Check.eq("超大帧率使用默认值", p.fps, 30)
    Check.eq("超大负宽度使用默认值", p.width, 0)
    Check.eq("留白限制", p.padding, 8192)
    Check.eq("工程时间上限", p.start, 86_400)
    Check.eq("手动聚焦时间上限", p.manual.first?.end, 86_400)
    Check.eq("字幕时间上限", p.captions.first?.end, 86_400)
    Check.eq("超大时间不转整数", TimeFormat.clock(1e20), "--:--")
    Check.eq("超大时长不转整数", TimeFormat.short(1e300), "--")
    Check.eq("24 小时仍能显示", TimeFormat.clock(86_400), "1440:00.00")
}

func testMotion() {
    print("运镜")
    Check.eq("自动缩放起点", MotionTimeline.autoZoom(param: 175, ageMs: 0), 100)
    Check.eq("自动缩放顶点", MotionTimeline.autoZoom(param: 175, ageMs: 250), 175)
    Check.eq("自动缩放保持", MotionTimeline.autoZoom(param: 175, ageMs: 1500), 175)
    Check.eq("自动缩放结束", MotionTimeline.autoZoom(param: 175, ageMs: 1750), 100)
    let (c, o) = MotionTimeline.crop(dimension: 1000, zoom: 200, focus: 100)
    Check.eq("裁切宽度", c, 500)
    Check.eq("裁切贴边", o, 0)
    let out = StudioProject.outputSize(sourceWidth: 1920, sourceHeight: 1080, targetWidth: 1281)
    Check.eq("输出宽", out.0, 1280)
    Check.eq("输出高", out.1, 720)

    var p = StudioProject(inputURL: URL(fileURLWithPath: "/tmp/a.mp4"))
    p.fps = 10
    p.zoom = 200
    p.cursor = true
    p.autoZoom = true
    p.manual = [ManualFocus(start: 0.5, end: 0.8, x: 0.25, y: 0.5)]
    p.normalize()
    let trace = [
        TraceSample(timeMs: 0, x: 0.1, y: 0.1, click: false),
        TraceSample(timeMs: 100, x: 0.8, y: 0.2, click: true),
    ]
    let tl = MotionTimeline.build(project: p, trace: trace, width: 200, height: 100, duration: 1)
    Check.truth("有帧", !tl.frames.isEmpty)
    let clicked = tl.frame(at: 0.2)
    Check.eq("点击后缩放", clicked?.zoom, MotionTimeline.autoZoom(param: 200, ageMs: 100))
    Check.eq("点击焦点", clicked?.focusX, 160)
    let manual = tl.frame(at: 0.6)
    Check.eq("手动缩放", manual?.zoom, 200)
    Check.eq("手动隐藏光标", manual?.showPointer, false)
    Check.eq("手动焦点 x", manual?.focusX, 50)
    let outside = tl.frame(at: 0)
    Check.eq("点击前不缩放", outside?.zoom, 100)
    Check.eq("点击前显示光标", outside?.showPointer, true)

    var continuous = StudioProject(inputURL: p.inputURL)
    continuous.fps = 60
    let clicks = [TraceSample(timeMs: 1400, x: 0.2, y: 0.7, click: true),
                  TraceSample(timeMs: 3600, x: 0.8, y: 0.2, click: true)]
    let track = MotionTimeline.build(project: continuous, trace: clicks, width: 1920, height: 1080,
                                     duration: 8, engine: .metal)
    Check.eq("硬件预览帧数", track.frames.count, 480)
    Check.truth("首击前已拉近", (track.frame(at: 1.2)?.zoom ?? 0) > 150)
    Check.eq("两击之间持续跟镜", track.frame(at: 3.3)?.zoom, 175)
    Check.eq("运镜帧 C 布局", MemoryLayout<CameraFrameC>.stride, 40)
    var bare = p
    bare.traceURL = nil
    bare.manual = []
    let noTrace = MotionTimeline.build(project: bare, trace: [], width: 200, height: 100, duration: 0.2)
    Check.eq("无轨迹不画光标", noTrace.frames.allSatisfy { !$0.showPointer }, true)
}

func testCLIArguments() throws {
    print("CLI 参数")
    Check.eq("避免在签名包内生成 Python 缓存", Toolchain.environment["PYTHONDONTWRITEBYTECODE"], "1")
    let script = URL(fileURLWithPath: "/repo/scripts/studio.py")
    let project = URL(fileURLWithPath: "/tmp/p.json")
    let mp4 = URL(fileURLWithPath: "/tmp/out.mp4")
    let png = URL(fileURLWithPath: "/tmp/f.png")
    let cli = StudioCLI(toolchain: Toolchain())
    Check.eq("硬件引擎直接导出",
             cli.exportArguments(script: script, project: project, output: mp4, engine: .metal),
             ["export", project.path, mp4.path])
    Check.eq("指定均衡压缩编码",
             cli.exportArguments(script: nil, project: project, output: mp4, engine: .metal, encoder: .balanced),
             ["export", project.path, mp4.path, "--encoder", "balanced"])
    Check.eq("指定省电硬件编码",
             cli.exportArguments(script: nil, project: project, output: mp4, engine: .metal, encoder: .vt),
             ["export", project.path, mp4.path, "--encoder", "vt"])
    Check.eq("兼容引擎不传多核参数",
             cli.exportArguments(script: script, project: project, output: mp4, engine: .rust, encoder: .vt),
             [script.path, "export", project.path, mp4.path, "--engine", "rust"])
    Check.eq("硬件引擎直接预览",
             cli.previewArguments(script: script, project: project, output: png, engine: .metal, time: 1.25),
             ["preview", project.path, png.path, "--time", "1.25"])
    Check.eq(
        "导出参数",
        cli.exportArguments(script: script, project: project, output: mp4, engine: .rust),
        [script.path, "export", project.path, mp4.path, "--engine", "rust"]
    )
    Check.eq(
        "抠像只在导出时显式开启",
        cli.exportArguments(script: script, project: project, output: mp4, engine: .blood, cutout: true),
        [script.path, "export", project.path, mp4.path, "--engine", "blood", "--cutout", "ane"]
    )
    Check.eq(
        "预览参数",
        cli.previewArguments(script: script, project: project, output: png, engine: .blood, time: 1.25),
        [script.path, "preview", project.path, png.path, "--engine", "blood", "--time", "1.25"]
    )
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sj-cli-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    var p = StudioProject(inputURL: URL(fileURLWithPath: "rel.mp4", relativeTo: dir))
    p.normalize()
    let written = try StudioCLI.writeTemporaryProject(p, in: dir)
    let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: written)) as? [String: Any]
    let input = obj?["input"] as? String ?? ""
    Check.truth("临时工程用绝对路径", input.hasPrefix("/"), input)
    Check.eq("日志截取", StudioCLI.lastMeaningfulLines("a\n\nb\nc", count: 2), "b\nc")
    Check.eq("日志过滤进度行", StudioCLI.lastMeaningfulLines("错误详情\n渲染分段 0 30/100\n渲染分段 0 60/100", count: 2), "错误详情")

    let last = p.previewTime(2, sourceDuration: 2)
    Check.eq("片尾使用最后一帧", last, 59.0 / 30)
    p.start = 0.5
    p.end = 1.034
    p.speed = 2
    Check.eq("裁切和倍速后保留尾部不足一帧的画面", p.previewTime(3, sourceDuration: 3), 0.5 + 16.0 / 30)
    p.end = 0
    let partial = p.previewTime(1, sourceDuration: 0.9668)
    let args = cli.previewArguments(script: script, project: project, output: png, engine: .rust, time: partial)
    Check.eq("接近终点时不把时间舍入到范围外", Double(args.last ?? ""), 0.5 + 14.0 / 30)
    Check.eq("短于一帧时使用起点", p.previewTime(1, sourceDuration: 0.501), 0.5)
}

func testExportCancellation() async throws {
    print("取消后重新导出")
    let fm = FileManager.default
    let dir = try StudioCLI.temporaryDirectory()
    defer { try? fm.removeItem(at: dir) }
    let scripts = dir.appendingPathComponent("scripts")
    try fm.createDirectory(at: scripts, withIntermediateDirectories: false)
    let stub = """
    import pathlib, sys, time
    out = pathlib.Path(sys.argv[3])
    if not pathlib.Path("interrupted").exists():
        pathlib.Path(str(out) + ".part" + out.suffix).write_text("part")
        try:
            print("ready", file=sys.stderr, flush=True)
            time.sleep(5)
        except KeyboardInterrupt:
            pathlib.Path("interrupted").touch()
            sys.exit(1)
    out.write_text("new")
    """
    try stub.write(to: scripts.appendingPathComponent("studio.py"), atomically: true, encoding: .utf8)
    let python = Toolchain.which("python3")
    let cli = StudioCLI(toolchain: Toolchain(python: python, ffmpeg: python, ffprobe: python, studioRoot: dir))
    let p = StudioProject(inputURL: dir.appendingPathComponent("example.mp4"))
    let out = dir.appendingPathComponent("result.mp4")
    try Data("old".utf8).write(to: out)
    let runner = ProcessRunner()
    do {
        _ = try await cli.export(project: p, to: out, engine: .blood, runner: runner) { line in
            if line == "ready" { runner.cancel() }
        }
        Check.truth("取消应中止导出", false)
    } catch is CancellationError {
        Check.truth("Python 收到中断", fm.fileExists(atPath: dir.appendingPathComponent("interrupted").path))
    }
    Check.eq("原文件保留", try Data(contentsOf: out), Data("old".utf8))
    Check.truth("没有导出临时文件", try !fm.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix(".双镜-") })
    _ = try await cli.export(project: p, to: out, engine: .blood, runner: ProcessRunner())
    Check.eq("再次导出成功", try Data(contentsOf: out), Data("new".utf8))
}

func testColorsAndTime() {
    print("颜色与时间")
    Check.eq("颜色规范化", StudioProject.normalizedColor("4657ba"), "#4657BA")
    Check.eq("非法颜色", StudioProject.normalizedColor("blue") == nil, true)
    let rgb = StudioProject.rgb("#181531")
    Check.eq("红", rgb.0, 0x18)
    Check.eq("绿", rgb.1, 0x15)
    Check.eq("蓝", rgb.2, 0x31)
    Check.eq("时钟", TimeFormat.clock(62.3), "01:02.30")
    let base = URL(fileURLWithPath: "/work", isDirectory: true)
    Check.eq("路径解析", StudioProject.resolve("a.mp4", base: base).path, "/work/a.mp4")
    Check.eq("绝对路径解析", StudioProject.resolve("/abs/a.mp4", base: URL(fileURLWithPath: "/work")).path, "/abs/a.mp4")
}

func testLocalization() {
    print("双语本地化")
    let prev = L10n.shared.language
    defer { L10n.shared.language = prev }
    L10n.shared.language = .zhHans
    Check.eq("中文模式", L.isEnglish, false)
    Check.eq("中文短时长", TimeFormat.short(8), "8.0 秒")
    Check.eq("中文编码预设", EncoderProfile.balanced.title, "均衡压缩")
    Check.eq("中文运镜模式", CameraMode.recordly.title, "连续跟镜")
    L10n.shared.language = .en
    Check.eq("英文模式", L.isEnglish, true)
    Check.eq("英文短时长", TimeFormat.short(8), "8.0 s")
    Check.eq("英文编码预设", EncoderProfile.balanced.title, "Balanced")
    Check.eq("英文运镜模式", CameraMode.recordly.title, "Smooth Follow")
}

do {
    testRecordingPhase()
    try testProjectRoundTrip()
    try testStudioCanvas()
    try testProjectLimits()
    try testTrace()
    testMotion()
    try testCLIArguments()
    try await testExportCancellation()
    testColorsAndTime()
    testLocalization()
} catch {
    Check.failed += 1
    print("异常：\(error)")
}

if Check.failed == 0 {
    print("全部通过")
    exit(0)
} else {
    print("失败 \(Check.failed) 项")
    exit(1)
}
