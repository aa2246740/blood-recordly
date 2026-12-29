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
    let file = dir.appendingPathComponent("工程.duojing")
    try p.save(to: file)
    let loaded = try StudioProject.load(from: file)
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
    Check.eq(
        "导出参数",
        cli.exportArguments(script: script, project: project, output: mp4, engine: .rust),
        [script.path, "export", project.path, mp4.path, "--engine", "rust"]
    )
    Check.eq(
        "预览参数",
        cli.previewArguments(script: script, project: project, output: png, engine: .blood, time: 1.25),
        [script.path, "preview", project.path, png.path, "--engine", "blood", "--time", "1.250"]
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

do {
    try testProjectRoundTrip()
    try testTrace()
    testMotion()
    try testCLIArguments()
    testColorsAndTime()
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
