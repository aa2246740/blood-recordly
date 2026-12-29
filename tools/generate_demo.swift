import AVFoundation
import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - 颜色与绘图辅助

private func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(
        colorSpace: CGColorSpaceCreateDeviceRGB(),
        components: [r / 255.0, g / 255.0, b / 255.0, a]
    )!
}

private func hexColor(_ hex: UInt32, _ a: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF)
    let g = CGFloat((hex >> 8) & 0xFF)
    let b = CGFloat(hex & 0xFF)
    return rgba(r, g, b, a)
}

private func clamp01(_ v: Double) -> Double {
    max(0.0, min(1.0, v))
}

private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    if edge1 <= edge0 { return x >= edge1 ? 1.0 : 0.0 }
    let t = clamp01((x - edge0) / (edge1 - edge0))
    return t * t * (3.0 - 2.0 * t)
}

private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
    a + (b - a) * t
}

private func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    let r = min(radius, min(rect.width, rect.height) * 0.5)
    let path = CGMutablePath()
    path.addRoundedRect(in: rect, cornerWidth: r, cornerHeight: r)
    return path
}

private func fillRoundedRect(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat, color: CGColor) {
    ctx.saveGState()
    ctx.addPath(roundedRectPath(rect, radius: radius))
    ctx.setFillColor(color)
    ctx.fillPath()
    ctx.restoreGState()
}

private func strokeRoundedRect(
    _ ctx: CGContext,
    _ rect: CGRect,
    radius: CGFloat,
    color: CGColor,
    lineWidth: CGFloat = 1.0
) {
    ctx.saveGState()
    ctx.addPath(roundedRectPath(rect, radius: radius))
    ctx.setStrokeColor(color)
    ctx.setLineWidth(lineWidth)
    ctx.strokePath()
    ctx.restoreGState()
}

private func fillLinearGradient(
    _ ctx: CGContext,
    in rect: CGRect,
    radius: CGFloat = 0,
    colors: [CGColor],
    start: CGPoint,
    end: CGPoint
) {
    ctx.saveGState()
    if radius > 0 {
        ctx.addPath(roundedRectPath(rect, radius: radius))
        ctx.clip()
    } else {
        ctx.clip(to: rect)
    }
    let cs = CGColorSpaceCreateDeviceRGB()
    if let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: nil) {
        ctx.drawLinearGradient(grad, start: start, end: end, options: [])
    }
    ctx.restoreGState()
}

private func fillRadialGlow(
    _ ctx: CGContext,
    center: CGPoint,
    radius: CGFloat,
    innerColor: CGColor,
    outerColor: CGColor
) {
    ctx.saveGState()
    let cs = CGColorSpaceCreateDeviceRGB()
    if let grad = CGGradient(colorsSpace: cs, colors: [innerColor, outerColor] as CFArray, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            grad,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: radius,
            options: []
        )
    }
    ctx.restoreGState()
}

// MARK: - CoreText 中文字体绘制（适配左上角翻转坐标系）

private enum TextAlign {
    case left
    case center
    case right
}

private final class FontCache {
    private var cache: [String: CTFont] = [:]

    func ui(size: CGFloat, bold: Bool = false) -> CTFont {
        let key = "ui-\(size)-\(bold)"
        if let f = cache[key] { return f }
        let name = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
        let font = CTFontCreateWithName(name as CFString, size, nil)
        cache[key] = font
        return font
    }

    func medium(size: CGFloat) -> CTFont {
        let key = "med-\(size)"
        if let f = cache[key] { return f }
        let font = CTFontCreateWithName("PingFangSC-Medium" as CFString, size, nil)
        cache[key] = font
        return font
    }

    func mono(size: CGFloat, bold: Bool = false) -> CTFont {
        let key = "mono-\(size)-\(bold)"
        if let f = cache[key] { return f }
        let name = bold ? "Menlo-Bold" : "Menlo-Regular"
        let font = CTFontCreateWithName(name as CFString, size, nil)
        cache[key] = font
        return font
    }
}

private func drawText(
    _ ctx: CGContext,
    _ text: String,
    x: CGFloat,
    centerY: CGFloat,
    font: CTFont,
    color: CGColor,
    align: TextAlign = .left
) {
    let attrs: [CFString: Any] = [
        kCTFontAttributeName: font,
        kCTForegroundColorAttributeName: color,
    ]
    let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
    let line = CTLineCreateWithAttributedString(attrStr)

    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var leading: CGFloat = 0
    let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

    let dx: CGFloat
    switch align {
    case .left: dx = 0
    case .center: dx = -width * 0.5
    case .right: dx = -width
    }
    let baselineY = centerY + (ascent - descent) * 0.5

    ctx.saveGState()
    ctx.translateBy(x: x + dx, y: baselineY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.textMatrix = .identity
    ctx.textPosition = .zero
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

// MARK: - 演示剧本与指针轨迹（与 UI 控件中心精确对齐）

private struct TracePoint {
    let frame: Int
    let timeMs: Int
    let x: Double
    let y: Double
    let click: Int
}

private struct Waypoint {
    let time: Double
    let x: Double
    let y: Double
}

private let screenWidth = 1280
private let screenHeight = 720
private let webcamWidth = 480
private let webcamHeight = 360
private var fps = 30
private var totalFrames = 240 // 8.0 秒
private var outputWidth = 1280
private var outputHeight = 720

// 关键交互控件中心（左上角坐标系，像素）
private let toggleSwitchRect = CGRect(x: 256, y: 479, width: 46, height: 24)
private let toggleClickNormX = Double(toggleSwitchRect.midX) / Double(screenWidth)   // 0.2180
private let toggleClickNormY = Double(toggleSwitchRect.midY) / Double(screenHeight)  // 0.6819

private let buildBtnRect = CGRect(x: 990, y: 107, width: 164, height: 28)
private let buildClickNormX = Double(buildBtnRect.midX) / Double(screenWidth)        // 0.8375
private let buildClickNormY = Double(buildBtnRect.midY) / Double(screenHeight)       // 0.1681

private var click1Frame = 42   // 1400 ms：点击「自动运镜」开关
private var click2Frame = 108  // 3600 ms：点击「▶ 运行构建」按钮

private func generateTrace() -> [TracePoint] {
    let waypoints: [Waypoint] = [
        Waypoint(time: 0.00, x: 0.5200, y: 0.3600),
        Waypoint(time: 0.45, x: 0.4700, y: 0.4200),
        Waypoint(time: 1.22, x: toggleClickNormX, y: toggleClickNormY),
        Waypoint(time: 1.75, x: toggleClickNormX, y: toggleClickNormY),
        Waypoint(time: 2.60, x: 0.2450, y: 0.6400),
        Waypoint(time: 3.42, x: buildClickNormX, y: buildClickNormY),
        Waypoint(time: 3.95, x: buildClickNormX, y: buildClickNormY),
        Waypoint(time: 4.95, x: 0.7950, y: 0.2550),
        Waypoint(time: 5.55, x: 0.5350, y: 0.7650),
        Waypoint(time: 7.35, x: 0.5150, y: 0.7800),
        Waypoint(time: 8.00, x: 0.5050, y: 0.7650),
    ]

    var points: [TracePoint] = []
    points.reserveCapacity(totalFrames)

    for frame in 0..<totalFrames {
        let t = Double(frame) / Double(fps)
        let timeMs = Int((t * 1000.0).rounded())

        var segIdx = 0
        while segIdx + 1 < waypoints.count - 1 && t > waypoints[segIdx + 1].time {
            segIdx += 1
        }
        let a = waypoints[segIdx]
        let b = waypoints[segIdx + 1]
        let u = smoothstep(a.time, b.time, t)
        let nx = clamp01(lerp(a.x, b.x, u))
        let ny = clamp01(lerp(a.y, b.y, u))
        let click = (frame == click1Frame || frame == click2Frame) ? 1 : 0
        points.append(TracePoint(frame: frame, timeMs: timeMs, x: nx, y: ny, click: click))
    }
    return points
}

// MARK: - 渲染模拟桌面教程画面（1280x720）

private func renderScreenFrame(
    _ ctx: CGContext,
    frame: Int,
    trace: TracePoint,
    fonts: FontCache
) {
    let w = CGFloat(screenWidth)
    let h = CGFloat(screenHeight)
    let t = Double(frame) / Double(fps)

    // 坐标系切换为左上角 (0, 0)
    ctx.saveGState()
    ctx.translateBy(x: 0, y: h)
    ctx.scaleBy(x: 1, y: -1)

    // 1. 原创渐变壁纸与柔和氛围光斑
    fillLinearGradient(
        ctx,
        in: CGRect(x: 0, y: 0, width: w, height: h),
        colors: [hexColor(0x0A0F1E), hexColor(0x131C36), hexColor(0x1A2242)],
        start: CGPoint(x: 0, y: 0),
        end: CGPoint(x: w, y: h)
    )
    fillRadialGlow(
        ctx,
        center: CGPoint(x: 240, y: 150),
        radius: 420,
        innerColor: hexColor(0x4F46E5, 0.24),
        outerColor: hexColor(0x4F46E5, 0.0)
    )
    fillRadialGlow(
        ctx,
        center: CGPoint(x: 1060, y: 180),
        radius: 380,
        innerColor: hexColor(0x0EA5E9, 0.18),
        outerColor: hexColor(0x0EA5E9, 0.0)
    )
    fillRadialGlow(
        ctx,
        center: CGPoint(x: 680, y: 660),
        radius: 360,
        innerColor: hexColor(0x8B5CF6, 0.14),
        outerColor: hexColor(0x8B5CF6, 0.0)
    )

    // 2. macOS 风格顶部菜单栏
    let menuRect = CGRect(x: 0, y: 0, width: w, height: 28)
    ctx.setFillColor(hexColor(0x0E1424, 0.88))
    ctx.fill(menuRect)
    ctx.setFillColor(hexColor(0xFFFFFF, 0.08))
    ctx.fill(CGRect(x: 0, y: 27, width: w, height: 1))

    // 原创双镜图标（双圆交叠）
    ctx.setFillColor(hexColor(0x60A5FA, 0.92))
    ctx.fillEllipse(in: CGRect(x: 15, y: 8, width: 11, height: 11))
    ctx.setFillColor(hexColor(0xA78BFA, 0.85))
    ctx.fillEllipse(in: CGRect(x: 22, y: 8, width: 11, height: 11))

    drawText(ctx, "云脉工作台", x: 44, centerY: 14, font: fonts.ui(size: 12.5, bold: true), color: hexColor(0xF1F5F9))
    let menus = ["文件", "编辑", "视图", "运镜", "导出", "帮助"]
    var mx: CGFloat = 126
    for item in menus {
        drawText(ctx, item, x: mx, centerY: 14, font: fonts.ui(size: 12), color: hexColor(0xCBD5E1))
        mx += 42
    }

    // 菜单栏右侧状态
    // 迷你信号条
    for i in 0..<4 {
        let bh = CGFloat(4 + i * 2)
        ctx.setFillColor(hexColor(0xE2E8F0, 0.85))
        ctx.fill(CGRect(x: 1126 + CGFloat(i) * 4.5, y: 19 - bh, width: 2.5, height: bh))
    }
    // 迷你电池图标
    strokeRoundedRect(ctx, CGRect(x: 1152, y: 9, width: 22, height: 10), radius: 2.5, color: hexColor(0xCBD5E1, 0.85), lineWidth: 1)
    fillRoundedRect(ctx, CGRect(x: 1154, y: 11, width: 17, height: 6), radius: 1.5, color: hexColor(0x4ADE80, 0.95))
    ctx.setFillColor(hexColor(0xCBD5E1, 0.85))
    ctx.fill(CGRect(x: 1175, y: 12, width: 2, height: 4))
    drawText(ctx, "周二 09:42", x: 1264, centerY: 14, font: fonts.ui(size: 12), color: hexColor(0xE2E8F0), align: .right)

    // 3. 主应用窗口（居中浮层）
    let winRect = CGRect(x: 96, y: 54, width: 1088, height: 590)
    // 柔和投影
    fillRoundedRect(ctx, winRect.insetBy(dx: -8, dy: -4).offsetBy(dx: 0, dy: 14), radius: 20, color: hexColor(0x000000, 0.36))
    fillRoundedRect(ctx, winRect.insetBy(dx: -3, dy: -2).offsetBy(dx: 0, dy: 6), radius: 16, color: hexColor(0x000000, 0.28))

    // 窗口主背景并裁剪圆角
    ctx.saveGState()
    ctx.addPath(roundedRectPath(winRect, radius: 14))
    ctx.clip()

    ctx.setFillColor(hexColor(0x0E1320))
    ctx.fill(winRect)

    // 窗口标题栏
    let titleBar = CGRect(x: 96, y: 54, width: 1088, height: 46)
    fillLinearGradient(
        ctx,
        in: titleBar,
        colors: [hexColor(0x1B243B), hexColor(0x151D31)],
        start: CGPoint(x: 0, y: 54),
        end: CGPoint(x: 0, y: 100)
    )
    ctx.setFillColor(hexColor(0xFFFFFF, 0.08))
    ctx.fill(CGRect(x: 96, y: 99, width: 1088, height: 1))

    // 红黄绿窗口按钮
    let lights: [(CGFloat, UInt32)] = [(118, 0xFF5F57), (138, 0xFEBC2E), (158, 0x28C840)]
    for (lx, col) in lights {
        ctx.setFillColor(hexColor(col))
        ctx.fillEllipse(in: CGRect(x: lx - 6, y: 71, width: 12, height: 12))
    }

    // 窗口标题与路径胶囊
    fillRoundedRect(ctx, CGRect(x: 204, y: 65, width: 326, height: 24), radius: 7, color: hexColor(0x0F172A, 0.72))
    strokeRoundedRect(ctx, CGRect(x: 204, y: 65, width: 326, height: 24), radius: 7, color: hexColor(0xFFFFFF, 0.08))
    drawText(ctx, "双镜工作台  /  示例工程配置.json", x: 367, centerY: 77, font: fonts.medium(size: 12), color: hexColor(0xE2E8F0), align: .center)

    // 标题栏右侧中性提示徽章
    fillRoundedRect(ctx, CGRect(x: 964, y: 65, width: 200, height: 24), radius: 7, color: hexColor(0x1E293B, 0.85))
    strokeRoundedRect(ctx, CGRect(x: 964, y: 65, width: 200, height: 24), radius: 7, color: hexColor(0x6366F1, 0.35))
    ctx.setFillColor(hexColor(0x38BDF8))
    ctx.fillEllipse(in: CGRect(x: 978, y: 74, width: 6, height: 6))
    drawText(ctx, "模拟操作 · 非跑分", x: 992, centerY: 77, font: fonts.medium(size: 11.5), color: hexColor(0xC7D2FE))

    // 左侧导航栏
    let sidebarRect = CGRect(x: 96, y: 100, width: 236, height: 544)
    ctx.setFillColor(hexColor(0x12192B))
    ctx.fill(sidebarRect)
    ctx.setFillColor(hexColor(0xFFFFFF, 0.07))
    ctx.fill(CGRect(x: 331, y: 100, width: 1, height: 544))

    drawText(ctx, "示例素材列表", x: 114, centerY: 122, font: fonts.ui(size: 11, bold: true), color: hexColor(0x64748B))

    let files: [(String, String, UInt32, Bool)] = [
        ("示例配置.json", "JSON", 0x38BDF8, true),
        ("指针轨迹.csv", "CSV", 0xA78BFA, false),
        ("渐变主题.json", "JSON", 0xFB923C, false),
        ("字幕列表.txt", "TXT", 0x4ADE80, false),
        ("模拟机位.mov", "MOV", 0x94A3B8, false),
    ]
    for (idx, item) in files.enumerated() {
        let ry = CGFloat(140 + idx * 38)
        let rowRect = CGRect(x: 108, y: ry, width: 212, height: 32)
        if item.3 {
            fillRoundedRect(ctx, rowRect, radius: 7, color: hexColor(0x1E2C4A))
            fillRoundedRect(ctx, CGRect(x: 108, y: ry + 6, width: 3, height: 20), radius: 1.5, color: hexColor(0x38BDF8))
        }
        fillRoundedRect(ctx, CGRect(x: 118, y: ry + 7, width: 34, height: 18), radius: 4, color: hexColor(item.2, 0.16))
        drawText(ctx, item.1, x: 135, centerY: ry + 16, font: fonts.mono(size: 9.5, bold: true), color: hexColor(item.2), align: .center)
        drawText(
            ctx,
            item.0,
            x: 160,
            centerY: ry + 16,
            font: fonts.ui(size: 12.5, bold: item.3),
            color: item.3 ? hexColor(0xF8FAFC) : hexColor(0xCBD5E1)
        )
    }

    // 侧边栏分隔线 + 实时运镜控制卡片（点击目标 #1）
    ctx.setFillColor(hexColor(0xFFFFFF, 0.07))
    ctx.fill(CGRect(x: 114, y: 356, width: 200, height: 1))
    drawText(ctx, "运镜参数概览", x: 114, centerY: 376, font: fonts.ui(size: 11, bold: true), color: hexColor(0x64748B))

    let miniStats: [(String, String)] = [
        ("目标缩放", "185%"),
        ("指针平滑", "65%"),
        ("画布边距", "36 px"),
    ]
    for (idx, st) in miniStats.enumerated() {
        let sy = CGFloat(396 + idx * 20)
        drawText(ctx, st.0, x: 114, centerY: sy, font: fonts.ui(size: 11.5), color: hexColor(0x94A3B8))
        drawText(ctx, st.1, x: 312, centerY: sy, font: fonts.mono(size: 11), color: hexColor(0xE2E8F0), align: .right)
    }

    let autoZoomAnim = smoothstep(1.40, 1.62, t)
    let toggleHover = smoothstep(1.05, 1.25, t) * (1.0 - smoothstep(2.40, 2.70, t))
    let cardRect = CGRect(x: 112, y: 454, width: 204, height: 74)
    fillRoundedRect(ctx, cardRect, radius: 10, color: hexColor(0x1A243B))
    let cardBorderCol = autoZoomAnim > 0.5
        ? hexColor(0x22C55E, 0.55)
        : (toggleHover > 0.2 ? hexColor(0x38BDF8, 0.55) : hexColor(0xFFFFFF, 0.09))
    strokeRoundedRect(ctx, cardRect, radius: 10, color: cardBorderCol, lineWidth: 1.2)

    drawText(ctx, "自动运镜聚焦", x: 124, centerY: 479, font: fonts.ui(size: 13, bold: true), color: hexColor(0xF8FAFC))
    let statusSub = autoZoomAnim > 0.5 ? "已启用 · 点击自动特写" : "点击启用平滑缩放"
    drawText(
        ctx,
        statusSub,
        x: 124,
        centerY: 505,
        font: fonts.ui(size: 11),
        color: autoZoomAnim > 0.5 ? hexColor(0x4ADE80) : hexColor(0x94A3B8)
    )

    // 交互开关本体（中心正对 click #1）
    let swR = CGFloat(lerp(51.0, 34.0, autoZoomAnim))
    let swG = CGFloat(lerp(65.0, 197.0, autoZoomAnim))
    let swB = CGFloat(lerp(85.0, 94.0, autoZoomAnim))
    fillRoundedRect(ctx, toggleSwitchRect, radius: 12, color: rgba(swR, swG, swB))
    let knobX = toggleSwitchRect.minX + 3 + CGFloat(autoZoomAnim) * (toggleSwitchRect.width - 24)
    ctx.setFillColor(hexColor(0xFFFFFF))
    ctx.fillEllipse(in: CGRect(x: knobX, y: toggleSwitchRect.minY + 3, width: 18, height: 18))

    // 侧边栏底部输出信息卡片
    let footCard = CGRect(x: 112, y: 544, width: 204, height: 82)
    fillRoundedRect(ctx, footCard, radius: 10, color: hexColor(0x0F1524))
    strokeRoundedRect(ctx, footCard, radius: 10, color: hexColor(0xFFFFFF, 0.06))
    drawText(ctx, "导出预设 · \(outputWidth)×\(outputHeight)", x: 124, centerY: 566, font: fonts.medium(size: 11.5), color: hexColor(0xE2E8F0))
    drawText(ctx, "帧率：\(fps) fps · sRGB", x: 124, centerY: 588, font: fonts.ui(size: 11), color: hexColor(0x94A3B8))
    drawText(ctx, "画中画：已关联模拟机位", x: 124, centerY: 608, font: fonts.ui(size: 11), color: hexColor(0x38BDF8))

    // 主工作区顶部工具栏（含点击目标 #2：运行构建按钮）
    let toolbarRect = CGRect(x: 332, y: 100, width: 852, height: 42)
    ctx.setFillColor(hexColor(0x141B2D))
    ctx.fill(toolbarRect)
    ctx.setFillColor(hexColor(0xFFFFFF, 0.07))
    ctx.fill(CGRect(x: 332, y: 141, width: 852, height: 1))

    // 文件页签
    fillRoundedRect(ctx, CGRect(x: 346, y: 107, width: 146, height: 28), radius: 7, color: hexColor(0x0E1320))
    strokeRoundedRect(ctx, CGRect(x: 346, y: 107, width: 146, height: 28), radius: 7, color: hexColor(0x38BDF8, 0.35))
    drawText(ctx, "示例配置.json", x: 419, centerY: 121, font: fonts.medium(size: 12), color: hexColor(0xF8FAFC), align: .center)
    drawText(ctx, "指针轨迹.csv", x: 544, centerY: 121, font: fonts.ui(size: 12), color: hexColor(0x64748B), align: .center)
    drawText(ctx, "渐变主题.json", x: 648, centerY: 121, font: fonts.ui(size: 12), color: hexColor(0x64748B), align: .center)

    // 「▶ 开始预览渲染」按钮（中心正对 click #2）
    let buildProgress = smoothstep(3.60, 5.15, t)
    let buildHover = smoothstep(3.22, 3.45, t) * (1.0 - smoothstep(4.20, 4.60, t))
    let btnColors: [CGColor]
    let btnLabel: String
    if t < 3.60 {
        btnColors = buildHover > 0.2
            ? [hexColor(0x6366F1), hexColor(0x38BDF8)]
            : [hexColor(0x4F46E5), hexColor(0x2563EB)]
        btnLabel = "▶ 开始预览渲染"
    } else if t < 5.15 {
        btnColors = [hexColor(0xD97706), hexColor(0xEA580C)]
        let pct = Int((buildProgress * 100.0).rounded())
        btnLabel = "◌ 渲染进度 \(pct)%"
    } else {
        btnColors = [hexColor(0x16A34A), hexColor(0x059669)]
        btnLabel = "✓ 预览渲染完成"
    }
    fillLinearGradient(
        ctx,
        in: buildBtnRect,
        radius: 7,
        colors: btnColors,
        start: CGPoint(x: buildBtnRect.minX, y: buildBtnRect.minY),
        end: CGPoint(x: buildBtnRect.maxX, y: buildBtnRect.maxY)
    )
    if buildHover > 0.2 && t < 3.60 {
        strokeRoundedRect(ctx, buildBtnRect.insetBy(dx: -1.5, dy: -1.5), radius: 8.5, color: hexColor(0x93C5FD, 0.75), lineWidth: 1.5)
    }
    drawText(ctx, btnLabel, x: buildBtnRect.midX, centerY: buildBtnRect.midY, font: fonts.ui(size: 12, bold: true), color: hexColor(0xFFFFFF), align: .center)

    // 中央配置编辑区
    let editorRect = CGRect(x: 332, y: 142, width: 536, height: 318)
    ctx.setFillColor(hexColor(0x0D121F))
    ctx.fill(editorRect)
    ctx.setFillColor(hexColor(0xFFFFFF, 0.06))
    ctx.fill(CGRect(x: 867, y: 142, width: 1, height: 318))

    // 点击自动运镜时第 4 行柔和翠绿闪光提示
    let line4Flash = max(0.0, 1.0 - abs(t - 1.75) / 0.75) * (t >= 1.40 ? 1.0 : 0.0)
    let line4Y: CGFloat = 142 + 24 + 3 * 27
    if autoZoomAnim > 0.05 {
        ctx.setFillColor(hexColor(0x22C55E, CGFloat(0.08 + 0.16 * line4Flash)))
        ctx.fill(CGRect(x: 332, y: line4Y - 12, width: 535, height: 25))
    }

    let autoValText = autoZoomAnim > 0.5 ? "true" : "false"
    let autoValColor = autoZoomAnim > 0.5 ? hexColor(0x4ADE80) : hexColor(0xF87171)

    let codeLines: [(String, [(String, CGColor)])] = [
        (" 1", [("{", hexColor(0x94A3B8))]),
        (" 2", [("  \"工程\": ", hexColor(0x7DD3FC)), ("\"双镜示例工程（模拟素材）\"", hexColor(0xFDE68A)), (",", hexColor(0x94A3B8))]),
        (" 3", [("  \"画面\": ", hexColor(0x7DD3FC)), ("\"\(outputWidth)×\(outputHeight) @ \(fps)fps\"", hexColor(0xFDE68A)), (",", hexColor(0x94A3B8))]),
        (" 4", [("  \"autoZoom\": ", hexColor(0x7DD3FC)), (autoValText, autoValColor), (",", hexColor(0x94A3B8))]),
        (" 5", [("  \"zoom\": ", hexColor(0x7DD3FC)), ("185", hexColor(0xC084FC)), (",  // 点击与手动聚焦倍率", hexColor(0x64748B))]),
        (" 6", [("  \"smoothing\": ", hexColor(0x7DD3FC)), ("65", hexColor(0xC084FC)), (", // 指针平滑强度", hexColor(0x64748B))]),
        (" 7", [("  \"padding\": ", hexColor(0x7DD3FC)), ("36", hexColor(0xC084FC)), (", \"radius\": ", hexColor(0x7DD3FC)), ("20", hexColor(0xC084FC)), (",", hexColor(0x94A3B8))]),
        (" 8", [("  \"背景渐变\": ", hexColor(0x7DD3FC)), ("[\"#3B4EC2\", \"#14132B\"]", hexColor(0x86EFAC)), (",", hexColor(0x94A3B8))]),
        (" 9", [("  \"导出格式\": ", hexColor(0x7DD3FC)), ("[\"MP4\", \"GIF\"]", hexColor(0xFDE68A)), (",", hexColor(0x94A3B8))]),
        ("10", [("  \"webcam\": ", hexColor(0x7DD3FC)), ("\"webcam.mov\"", hexColor(0x86EFAC))]),
        ("11", [("}", hexColor(0x94A3B8))]),
    ]

    for (idx, entry) in codeLines.enumerated() {
        let cy = CGFloat(166 + idx * 27)
        drawText(ctx, entry.0, x: 364, centerY: cy, font: fonts.mono(size: 12), color: hexColor(0x475569), align: .right)
        var curX: CGFloat = 382
        for (seg, col) in entry.1 {
            let font = seg.unicodeScalars.contains(where: { $0.value > 127 }) ? fonts.ui(size: 12.5) : fonts.mono(size: 12.5)
            drawText(ctx, seg, x: curX, centerY: cy, font: font, color: col)
            let attrs: [CFString: Any] = [kCTFontAttributeName: font]
            let astr = CFAttributedStringCreate(kCFAllocatorDefault, seg as CFString, attrs as CFDictionary)!
            let line = CTLineCreateWithAttributedString(astr)
            curX += CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
    }

    // 闪烁光标竖线（第 4 行末尾）
    if (frame / 15) % 2 == 0 {
        ctx.setFillColor(hexColor(0x38BDF8, 0.9))
        ctx.fill(CGRect(x: autoZoomAnim > 0.5 ? 548 : 556, y: line4Y - 8, width: 2, height: 16))
    }

    // 右侧运镜参数预览面板（仅展示工程设置与状态，不含任何虚构测速或校验结论）
    let inspRect = CGRect(x: 868, y: 142, width: 316, height: 318)
    ctx.setFillColor(hexColor(0x12192A))
    ctx.fill(inspRect)

    drawText(ctx, "运镜参数预览", x: 886, centerY: 168, font: fonts.ui(size: 13, bold: true), color: hexColor(0xF1F5F9))
    drawText(ctx, "模拟操作 · 非跑分", x: 886, centerY: 188, font: fonts.ui(size: 11), color: hexColor(0x64748B))

    let zoomRatio = CGFloat(lerp(0.35, 0.72, autoZoomAnim))
    let motionStrength = CGFloat(0.65 + 0.08 * sin(t * 1.4))

    // 缩放倍率条
    drawText(ctx, "镜头缩放倍率", x: 886, centerY: 222, font: fonts.ui(size: 11.5, bold: true), color: hexColor(0xA5B4FC))
    let zoomPct = Int(lerp(100.0, 185.0, autoZoomAnim).rounded())
    drawText(ctx, "\(zoomPct)%", x: 1164, centerY: 222, font: fonts.mono(size: 11.5), color: hexColor(0xE2E8F0), align: .right)
    fillRoundedRect(ctx, CGRect(x: 886, y: 234, width: 278, height: 10), radius: 5, color: hexColor(0x1E293B))
    fillLinearGradient(
        ctx,
        in: CGRect(x: 886, y: 234, width: 278 * zoomRatio, height: 10),
        radius: 5,
        colors: [hexColor(0x6366F1), hexColor(0x38BDF8)],
        start: CGPoint(x: 886, y: 234),
        end: CGPoint(x: 1164, y: 234)
    )

    // 指针平滑与动态强度条
    drawText(ctx, "指针平滑强度", x: 886, centerY: 266, font: fonts.ui(size: 11.5, bold: true), color: hexColor(0xFDBA74))
    drawText(ctx, "65%", x: 1164, centerY: 266, font: fonts.mono(size: 11.5), color: hexColor(0xE2E8F0), align: .right)
    fillRoundedRect(ctx, CGRect(x: 886, y: 278, width: 278, height: 10), radius: 5, color: hexColor(0x1E293B))
    fillLinearGradient(
        ctx,
        in: CGRect(x: 886, y: 278, width: 278 * motionStrength, height: 10),
        radius: 5,
        colors: [hexColor(0xF59E0B), hexColor(0xFB7185)],
        start: CGPoint(x: 886, y: 278),
        end: CGPoint(x: 1164, y: 278)
    )

    // 运镜缓动曲线预览框
    let chartRect = CGRect(x: 886, y: 306, width: 278, height: 74)
    fillRoundedRect(ctx, chartRect, radius: 8, color: hexColor(0x0B101D))
    strokeRoundedRect(ctx, chartRect, radius: 8, color: hexColor(0xFFFFFF, 0.06))
    for gy in 1...2 {
        ctx.setFillColor(hexColor(0xFFFFFF, 0.04))
        ctx.fill(CGRect(x: 892, y: chartRect.minY + CGFloat(gy) * 24, width: 266, height: 1))
    }

    ctx.saveGState()
    let wavePath = CGMutablePath()
    for i in 0..<24 {
        let px = chartRect.minX + 12 + CGFloat(i) * (254.0 / 23.0)
        let norm = Double(i) / 23.0
        let bell = sin(norm * .pi)
        let phase = t * 1.8 + norm * 4.2
        let amp = lerp(10.0, 18.0, autoZoomAnim)
        let py = chartRect.midY + CGFloat(-bell * amp * 0.65 + sin(phase) * 5.0)
        if i == 0 { wavePath.move(to: CGPoint(x: px, y: py)) }
        else { wavePath.addLine(to: CGPoint(x: px, y: py)) }
    }
    ctx.addPath(wavePath)
    ctx.setStrokeColor(hexColor(0x38BDF8, 0.92))
    ctx.setLineWidth(2.0)
    ctx.strokePath()
    ctx.restoreGState()

    // 状态胶囊网格（中性就绪标签）
    let renderStateLabel: String
    let renderStateColor: UInt32
    if t < 3.60 {
        renderStateLabel = "READY 就绪"
        renderStateColor = 0x38BDF8
    } else if t < 5.15 {
        renderStateLabel = "渲染中"
        renderStateColor = 0xF59E0B
    } else {
        renderStateLabel = "READY 完成"
        renderStateColor = 0x22C55E
    }
    let badges: [(String, String, UInt32)] = [
        ("运镜模式", autoZoomAnim > 0.5 ? "自动 + 手动" : "标准视图", autoZoomAnim > 0.5 ? 0x22C55E : 0x94A3B8),
        ("渲染管线", renderStateLabel, renderStateColor),
    ]
    for (idx, b) in badges.enumerated() {
        let bx = CGFloat(886 + idx * 143)
        let bRect = CGRect(x: bx, y: 394, width: 135, height: 48)
        fillRoundedRect(ctx, bRect, radius: 8, color: hexColor(0x182238))
        strokeRoundedRect(ctx, bRect, radius: 8, color: hexColor(b.2, 0.32))
        drawText(ctx, b.0, x: bx + 10, centerY: 410, font: fonts.ui(size: 10.5), color: hexColor(0x94A3B8))
        drawText(ctx, b.1, x: bx + 10, centerY: 429, font: fonts.ui(size: 12.5, bold: true), color: hexColor(b.2))
    }

    // 底部终端渲染进度抽屉（手动特写区域）
    let termRect = CGRect(x: 332, y: 460, width: 852, height: 184)
    ctx.setFillColor(hexColor(0x090D16))
    ctx.fill(termRect)
    ctx.setFillColor(hexColor(0xFFFFFF, 0.08))
    ctx.fill(CGRect(x: 332, y: 460, width: 852, height: 1))

    drawText(ctx, "终端渲染进度 · 模拟操作（非跑分）", x: 350, centerY: 480, font: fonts.ui(size: 11.5, bold: true), color: hexColor(0xCBD5E1))
    // 顶部进度条
    fillRoundedRect(ctx, CGRect(x: 966, y: 476, width: 198, height: 8), radius: 4, color: hexColor(0x1E293B))
    if buildProgress > 0.01 {
        fillLinearGradient(
            ctx,
            in: CGRect(x: 966, y: 476, width: 198 * CGFloat(buildProgress), height: 8),
            radius: 4,
            colors: buildProgress >= 0.99
                ? [hexColor(0x22C55E), hexColor(0x10B981)]
                : [hexColor(0x6366F1), hexColor(0x38BDF8)],
            start: CGPoint(x: 966, y: 476),
            end: CGPoint(x: 1164, y: 476)
        )
    }

    drawText(ctx, "$ make demo  # 示例工程离线模拟流程", x: 350, centerY: 506, font: fonts.mono(size: 12), color: hexColor(0x94A3B8))

    if t < 3.60 {
        drawText(
            ctx,
            "就绪：开启左侧「自动运镜聚焦」，再点右上角「开始预览渲染」查看进度",
            x: 350,
            centerY: 534,
            font: fonts.ui(size: 12),
            color: hexColor(0x64748B)
        )
    }
    if t >= 3.72 {
        drawText(
            ctx,
            "[1/4] 读取示例工程与轨迹数据（\(outputWidth)×\(outputHeight) · \(fps) fps）",
            x: 350,
            centerY: 530,
            font: fonts.ui(size: 12),
            color: hexColor(0xC7D2FE)
        )
    }
    if t >= 4.18 {
        drawText(
            ctx,
            "[2/4] 应用缩放倍率 185%、指针平滑 65% 与画布圆角 20 px",
            x: 350,
            centerY: 552,
            font: fonts.ui(size: 12),
            color: hexColor(0xFDE68A)
        )
    }
    if t >= 4.65 {
        drawText(
            ctx,
            "[3/4] 合成渐变背景、点击波纹、字幕与模拟机位画中画",
            x: 350,
            centerY: 574,
            font: fonts.ui(size: 12, bold: true),
            color: hexColor(0x7DD3FC)
        )
    }
    if t >= 5.15 {
        let bannerRect = CGRect(x: 348, y: 590, width: 620, height: 38)
        let manualPulse = smoothstep(5.65, 5.95, t) * (1.0 - smoothstep(7.05, 7.35, t))
        fillRoundedRect(ctx, bannerRect, radius: 8, color: hexColor(0x052E16, CGFloat(0.75 + 0.18 * manualPulse)))
        strokeRoundedRect(ctx, bannerRect, radius: 8, color: hexColor(0x22C55E, CGFloat(0.55 + 0.35 * manualPulse)), lineWidth: 1.4)
        drawText(
            ctx,
            "✓ 预览渲染已完成 · 当前为离线模拟界面（非实测跑分）",
            x: 364,
            centerY: 609,
            font: fonts.ui(size: 13, bold: true),
            color: hexColor(0x86EFAC)
        )
    }

    ctx.restoreGState() // 结束窗口圆角裁剪

    // 窗口外框高光描边
    strokeRoundedRect(ctx, winRect, radius: 14, color: hexColor(0xFFFFFF, 0.13), lineWidth: 1.0)

    // 4. 底部原创极简程序坞（Dock）
    let dockRect = CGRect(x: 492, y: 660, width: 296, height: 48)
    fillRoundedRect(ctx, dockRect, radius: 15, color: hexColor(0x131B2E, 0.82))
    strokeRoundedRect(ctx, dockRect, radius: 15, color: hexColor(0xFFFFFF, 0.14), lineWidth: 1.0)

    let dockColors: [(UInt32, UInt32, Bool)] = [
        (0x4F46E5, 0x6366F1, false),
        (0x0F766E, 0x14B8A6, false),
        (0x2563EB, 0x8B5CF6, true),
        (0xD97706, 0xF59E0B, false),
        (0x0284C7, 0x38BDF8, false),
    ]
    for (idx, ic) in dockColors.enumerated() {
        let ix = CGFloat(514 + idx * 54)
        let iRect = CGRect(x: ix, y: 666, width: 34, height: 34)
        fillLinearGradient(
            ctx,
            in: iRect,
            radius: 9,
            colors: [hexColor(ic.0), hexColor(ic.1)],
            start: CGPoint(x: ix, y: 666),
            end: CGPoint(x: ix + 34, y: 700)
        )
        switch idx {
        case 0:
            drawText(ctx, "</>", x: iRect.midX, centerY: iRect.midY, font: fonts.mono(size: 11.5, bold: true), color: hexColor(0xFFFFFF), align: .center)
        case 1:
            drawText(ctx, ">_", x: iRect.midX, centerY: iRect.midY, font: fonts.mono(size: 12, bold: true), color: hexColor(0xFFFFFF), align: .center)
        case 2:
            // 原创双镜叠加图标
            ctx.setFillColor(hexColor(0xFFFFFF, 0.90))
            ctx.fillEllipse(in: CGRect(x: ix + 7, y: 676, width: 13, height: 13))
            ctx.setFillColor(hexColor(0xBAE6FD, 0.82))
            ctx.fillEllipse(in: CGRect(x: ix + 14, y: 676, width: 13, height: 13))
        case 3:
            // 原创柱状遥测图标
            ctx.setFillColor(hexColor(0xFFFFFF, 0.95))
            fillRoundedRect(ctx, CGRect(x: ix + 8, y: 686, width: 4.5, height: 8), radius: 1.5, color: hexColor(0xFFFFFF, 0.92))
            fillRoundedRect(ctx, CGRect(x: ix + 14.75, y: 681, width: 4.5, height: 13), radius: 1.5, color: hexColor(0xFFFFFF, 0.95))
            fillRoundedRect(ctx, CGRect(x: ix + 21.5, y: 675, width: 4.5, height: 19), radius: 1.5, color: hexColor(0xFFFFFF, 0.98))
        default:
            // 原创文件夹图标
            fillRoundedRect(ctx, CGRect(x: ix + 8, y: 676, width: 9, height: 5), radius: 1.5, color: hexColor(0xE0F2FE, 0.95))
            fillRoundedRect(ctx, CGRect(x: ix + 8, y: 679, width: 18, height: 13), radius: 2.5, color: hexColor(0xFFFFFF, 0.95))
        }
        if ic.2 {
            ctx.setFillColor(hexColor(0xE2E8F0, 0.92))
            ctx.fillEllipse(in: CGRect(x: iRect.midX - 2, y: 702.5, width: 4, height: 4))
        }
    }

    // 注意：此处刻意不绘制鼠标指针与点击水波纹，留给双镜引擎根据 trace.csv 动态平滑合成。
    _ = trace
    ctx.restoreGState()
}

// MARK: - 渲染原创模拟主讲机位画面（480x360）

private func renderWebcamFrame(_ ctx: CGContext, frame: Int, fonts: FontCache) {
    let w = CGFloat(webcamWidth)
    let h = CGFloat(webcamHeight)
    let t = Double(frame) / Double(fps)

    ctx.saveGState()
    ctx.translateBy(x: 0, y: h)
    ctx.scaleBy(x: 1, y: -1)

    // 1. 柔和工作室墙面背景
    fillLinearGradient(
        ctx,
        in: CGRect(x: 0, y: 0, width: w, height: h),
        colors: [hexColor(0x11172B), hexColor(0x1B223C), hexColor(0x121829)],
        start: CGPoint(x: 0, y: 0),
        end: CGPoint(x: w, y: h)
    )

    // 声学木格栅背景纹理
    for i in 0..<12 {
        ctx.setFillColor(hexColor(0x0A0F1D, 0.42))
        ctx.fill(CGRect(x: CGFloat(14 + i * 14), y: 0, width: 6, height: h))
    }

    // 氛围灯带与暖色台灯光晕
    let pulse = 0.85 + 0.15 * sin(t * 1.8)
    fillRadialGlow(
        ctx,
        center: CGPoint(x: 110, y: 95),
        radius: 170,
        innerColor: hexColor(0x6366F1, CGFloat(0.28 * pulse)),
        outerColor: hexColor(0x6366F1, 0.0)
    )
    fillRadialGlow(
        ctx,
        center: CGPoint(x: 405, y: 120),
        radius: 155,
        innerColor: hexColor(0xF59E0B, 0.22),
        outerColor: hexColor(0xF59E0B, 0.0)
    )

    // 墙面氛围 LED 灯条
    ctx.saveGState()
    ctx.translateBy(x: 78, y: 74)
    ctx.rotate(by: -0.22)
    fillLinearGradient(
        ctx,
        in: CGRect(x: -56, y: -4, width: 112, height: 8),
        radius: 4,
        colors: [hexColor(0x38BDF8), hexColor(0x818CF8)],
        start: CGPoint(x: -56, y: 0),
        end: CGPoint(x: 56, y: 0)
    )
    ctx.restoreGState()

    // 背景书架轮廓
    fillRoundedRect(ctx, CGRect(x: 332, y: 66, width: 118, height: 10), radius: 3, color: hexColor(0x27324F))
    fillRoundedRect(ctx, CGRect(x: 350, y: 36, width: 14, height: 30), radius: 2, color: hexColor(0x3B4C73))
    fillRoundedRect(ctx, CGRect(x: 368, y: 42, width: 12, height: 24), radius: 2, color: hexColor(0x4F46E5, 0.7))
    fillRoundedRect(ctx, CGRect(x: 384, y: 32, width: 16, height: 34), radius: 2, color: hexColor(0x334155))
    fillRoundedRect(ctx, CGRect(x: 406, y: 44, width: 22, height: 22), radius: 11, color: hexColor(0xF59E0B, 0.75))

    // 2. 原创极简插画风主讲人物（呼吸起伏 + 讲解点头 + 自然眨眼）
    let breathe = CGFloat(sin(t * 2.1) * 2.5)
    let nod1 = sin(smoothstep(1.30, 1.90, t) * .pi) * 4.5
    let nod2 = sin(smoothstep(3.50, 4.10, t) * .pi) * 4.5
    let headOffsetY = breathe + CGFloat(nod1 + nod2)
    let headOffsetX = CGFloat(sin(t * 0.9) * 2.0)

    // 人物肩部与卫衣
    let bodyPath = CGMutablePath()
    bodyPath.addRoundedRect(in: CGRect(x: 132, y: 248 + breathe * 0.6, width: 216, height: 145), cornerWidth: 74, cornerHeight: 74)
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    fillLinearGradient(
        ctx,
        in: CGRect(x: 132, y: 248, width: 216, height: 145),
        colors: [hexColor(0x26344F), hexColor(0x182135)],
        start: CGPoint(x: 132, y: 248),
        end: CGPoint(x: 348, y: 360)
    )
    ctx.restoreGState()
    // 卫衣抽绳细节
    ctx.setStrokeColor(hexColor(0x94A3B8, 0.65))
    ctx.setLineWidth(2.5)
    ctx.move(to: CGPoint(x: 224, y: 274 + breathe * 0.6))
    ctx.addLine(to: CGPoint(x: 220, y: 322 + breathe * 0.6))
    ctx.move(to: CGPoint(x: 256, y: 274 + breathe * 0.6))
    ctx.addLine(to: CGPoint(x: 260, y: 322 + breathe * 0.6))
    ctx.strokePath()

    // 颈部
    fillRoundedRect(ctx, CGRect(x: 222 + headOffsetX * 0.4, y: 218 + headOffsetY * 0.5, width: 36, height: 42), radius: 14, color: hexColor(0xDFB192))

    // 耳机头梁
    ctx.saveGState()
    ctx.setStrokeColor(hexColor(0x475569))
    ctx.setLineWidth(10)
    ctx.addArc(center: CGPoint(x: 240 + headOffsetX, y: 158 + headOffsetY), radius: 64, startAngle: .pi, endAngle: 0, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()

    // 左右耳罩
    fillRoundedRect(ctx, CGRect(x: 170 + headOffsetX, y: 140 + headOffsetY, width: 19, height: 44), radius: 8, color: hexColor(0x4F46E5))
    fillRoundedRect(ctx, CGRect(x: 291 + headOffsetX, y: 140 + headOffsetY, width: 19, height: 44), radius: 8, color: hexColor(0x4F46E5))

    // 头部轮廓
    fillRoundedRect(ctx, CGRect(x: 190 + headOffsetX, y: 108 + headOffsetY, width: 100, height: 118), radius: 46, color: hexColor(0xF1C6A8))

    // 简洁头发造型
    fillRoundedRect(ctx, CGRect(x: 188 + headOffsetX, y: 102 + headOffsetY, width: 104, height: 46), radius: 26, color: hexColor(0x1E2538))
    ctx.setFillColor(hexColor(0x1E2538))
    ctx.fillEllipse(in: CGRect(x: 194 + headOffsetX, y: 118 + headOffsetY, width: 46, height: 22))

    // 柔和眉毛
    ctx.saveGState()
    ctx.setStrokeColor(hexColor(0x334155, 0.78))
    ctx.setLineWidth(2.4)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: 211 + headOffsetX, y: 152 + headOffsetY))
    ctx.addLine(to: CGPoint(x: 228 + headOffsetX, y: 150.5 + headOffsetY))
    ctx.move(to: CGPoint(x: 252 + headOffsetX, y: 150.5 + headOffsetY))
    ctx.addLine(to: CGPoint(x: 269 + headOffsetX, y: 152 + headOffsetY))
    ctx.strokePath()
    ctx.restoreGState()

    // 眼睛（每 3.2 秒自然眨眼一次）
    let blinkCycle = t.truncatingRemainder(dividingBy: 3.2)
    let isBlinking = blinkCycle > 2.95 && blinkCycle < 3.09
    let eyeY = 166 + headOffsetY
    if isBlinking {
        ctx.setStrokeColor(hexColor(0x1E293B))
        ctx.setLineWidth(2.6)
        ctx.move(to: CGPoint(x: 214 + headOffsetX, y: eyeY))
        ctx.addLine(to: CGPoint(x: 226 + headOffsetX, y: eyeY))
        ctx.move(to: CGPoint(x: 254 + headOffsetX, y: eyeY))
        ctx.addLine(to: CGPoint(x: 266 + headOffsetX, y: eyeY))
        ctx.strokePath()
    } else {
        ctx.setFillColor(hexColor(0x1E293B))
        ctx.fillEllipse(in: CGRect(x: 215 + headOffsetX, y: eyeY - 5, width: 9, height: 10))
        ctx.fillEllipse(in: CGRect(x: 256 + headOffsetX, y: eyeY - 5, width: 9, height: 10))
        ctx.setFillColor(hexColor(0xFFFFFF, 0.85))
        ctx.fillEllipse(in: CGRect(x: 218 + headOffsetX, y: eyeY - 3, width: 3, height: 3))
        ctx.fillEllipse(in: CGRect(x: 259 + headOffsetX, y: eyeY - 3, width: 3, height: 3))
    }

    // 自然友好微笑（讲解节点随语气轻柔开合）
    let speaking = ((t > 0.4 && t < 2.5) || (t > 3.2 && t < 5.3) || (t > 5.7 && t < 7.4))
    let mouthDepth = speaking ? CGFloat(7.5 + 3.5 * abs(sin(t * 8.5))) : 6.5
    ctx.saveGState()
    ctx.setStrokeColor(hexColor(0x9A4B4F))
    ctx.setLineWidth(2.8)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: 226 + headOffsetX, y: 193 + headOffsetY))
    ctx.addQuadCurve(
        to: CGPoint(x: 254 + headOffsetX, y: 193 + headOffsetY),
        control: CGPoint(x: 240 + headOffsetX, y: 193 + mouthDepth + headOffsetY)
    )
    ctx.strokePath()
    ctx.restoreGState()

    // 左下角桌面麦克风轮廓
    ctx.setStrokeColor(hexColor(0x334155))
    ctx.setLineWidth(6)
    ctx.move(to: CGPoint(x: 36, y: 360))
    ctx.addLine(to: CGPoint(x: 84, y: 294))
    ctx.strokePath()
    fillRoundedRect(ctx, CGRect(x: 74, y: 266, width: 30, height: 42), radius: 14, color: hexColor(0x1E293B))
    strokeRoundedRect(ctx, CGRect(x: 74, y: 266, width: 30, height: 42), radius: 14, color: hexColor(0x64748B, 0.5))

    // 左下角半透明铭牌胶囊
    fillRoundedRect(ctx, CGRect(x: 16, y: 318, width: 152, height: 26), radius: 13, color: hexColor(0x0B101D, 0.78))
    strokeRoundedRect(ctx, CGRect(x: 16, y: 318, width: 152, height: 26), radius: 13, color: hexColor(0xFFFFFF, 0.14))
    let dotAlpha = CGFloat(0.65 + 0.35 * sin(t * 4.0))
    ctx.setFillColor(hexColor(0x22C55E, dotAlpha))
    ctx.fillEllipse(in: CGRect(x: 27, y: 327.5, width: 7, height: 7))
    drawText(ctx, "主讲视角 · 模拟机位", x: 42, centerY: 331, font: fonts.medium(size: 11), color: hexColor(0xE2E8F0))

    ctx.restoreGState()
}

// MARK: - 视频编码输出（AVAssetWriter + CoreGraphics）

private func writePNG(from pixelBuffer: CVPixelBuffer, to url: URL) throws {
    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
        throw NSError(domain: "GenerateDemo", code: 10, userInfo: [NSLocalizedDescriptionKey: "无法读取像素缓冲区"])
    }

    let cs = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    guard let ctx = CGContext(
        data: base,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: cs,
        bitmapInfo: bitmapInfo
    ), let cgImage = ctx.makeImage() else {
        throw NSError(domain: "GenerateDemo", code: 11, userInfo: [NSLocalizedDescriptionKey: "无法生成预览图"])
    }

    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "GenerateDemo", code: 12, userInfo: [NSLocalizedDescriptionKey: "无法创建 PNG 写入目标"])
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "GenerateDemo", code: 13, userInfo: [NSLocalizedDescriptionKey: "写出 PNG 失败"])
    }
}

private func writeVideo(
    to url: URL,
    fileType: AVFileType,
    width: Int,
    height: Int,
    bitRate: Int,
    previewFrameIndex: Int?,
    previewURL: URL?,
    drawFrame: (CGContext, Int) -> Void
) throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: url.path) {
        try fm.removeItem(at: url)
    }

    let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
    let videoSettings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoMaxKeyFrameIntervalKey: fps,
        ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
    input.expectsMediaDataInRealTime = false

    let sourceAttrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
    ]
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: sourceAttrs
    )

    guard writer.canAdd(input) else {
        throw NSError(domain: "GenerateDemo", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法添加视频轨道到 AVAssetWriter"])
    }
    writer.add(input)

    guard writer.startWriting() else {
        throw writer.error ?? NSError(domain: "GenerateDemo", code: 2, userInfo: [NSLocalizedDescriptionKey: "startWriting 失败"])
    }
    writer.startSession(atSourceTime: .zero)

    guard let pool = adaptor.pixelBufferPool else {
        throw NSError(domain: "GenerateDemo", code: 3, userInfo: [NSLocalizedDescriptionKey: "无法获取 pixelBufferPool"])
    }

    let cs = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    for frame in 0..<totalFrames {
        while !input.isReadyForMoreMediaData {
            Thread.sleep(forTimeInterval: 0.002)
        }
        try autoreleasepool {
            var pbOpt: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOpt)
            guard status == kCVReturnSuccess, let pb = pbOpt else {
                throw NSError(domain: "GenerateDemo", code: 4, userInfo: [NSLocalizedDescriptionKey: "创建像素缓冲失败: \(status)"])
            }

            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
                if let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: cs,
                    bitmapInfo: bitmapInfo
                ) {
                    ctx.setAllowsAntialiasing(true)
                    ctx.setShouldAntialias(true)
                    ctx.setShouldSmoothFonts(true)
                    drawFrame(ctx, frame)
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])

            if let targetIdx = previewFrameIndex, let pURL = previewURL, frame == targetIdx {
                try writePNG(from: pb, to: pURL)
            }

            let pts = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
            if !adaptor.append(pb, withPresentationTime: pts) {
                throw writer.error ?? NSError(domain: "GenerateDemo", code: 5, userInfo: [NSLocalizedDescriptionKey: "写入第 \(frame) 帧失败"])
            }
        }
    }

    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    sem.wait()

    if writer.status != .completed {
        throw writer.error ?? NSError(domain: "GenerateDemo", code: 6, userInfo: [NSLocalizedDescriptionKey: "结束写入失败，状态: \(writer.status.rawValue)"])
    }
}

private func writeTraceCSV(_ trace: [TracePoint], to url: URL) throws {
    var lines: [String] = ["time_ms,x,y,click"]
    lines.reserveCapacity(trace.count + 1)
    for p in trace {
        lines.append(String(format: "%d,%.4f,%.4f,%d", p.timeMs, p.x, p.y, p.click))
    }
    let content = lines.joined(separator: "\n") + "\n"
    try content.write(to: url, atomically: true, encoding: .utf8)
}

// MARK: - 命令行入口

private func parseArgs() -> (outDir: String, previewDir: String?, preset: String) {
    var outDir = "examples/demo"
    var previewDir: String? = nil
    var preset = "720p30"
    var idx = 1
    let args = CommandLine.arguments
    while idx < args.count {
        switch args[idx] {
        case "--out-dir":
            if idx + 1 < args.count {
                outDir = args[idx + 1]
                idx += 2
            } else {
                idx += 1
            }
        case "--preview-dir":
            if idx + 1 < args.count {
                previewDir = args[idx + 1]
                idx += 2
            } else {
                idx += 1
            }
        case "--preset":
            if idx + 1 < args.count {
                preset = args[idx + 1]
                idx += 2
            } else {
                idx += 1
            }
        default:
            idx += 1
        }
    }
    return (outDir, previewDir, preset)
}

do {
    let opts = parseArgs()
    let is1080p60 = opts.preset == "1080p60"
    if is1080p60 {
        fps = 60
        totalFrames = 480
        outputWidth = 1920
        outputHeight = 1080
        click1Frame = 84
        click2Frame = 216
    }

    let fm = FileManager.default
    let outURL = URL(fileURLWithPath: opts.outDir, isDirectory: true)
    try fm.createDirectory(at: outURL, withIntermediateDirectories: true)

    var previewScreenURL: URL? = nil
    var previewWebcamURL: URL? = nil
    if let pDir = opts.previewDir {
        let pURL = URL(fileURLWithPath: pDir, isDirectory: true)
        try fm.createDirectory(at: pURL, withIntermediateDirectories: true)
        previewScreenURL = pURL.appendingPathComponent("fixture_screen_preview.png")
        previewWebcamURL = pURL.appendingPathComponent("fixture_webcam_preview.png")
    }

    let fonts = FontCache()
    let trace = generateTrace()

    let traceURL = outURL.appendingPathComponent("trace.csv")
    try writeTraceCSV(trace, to: traceURL)

    let screenURL = outURL.appendingPathComponent("screen.mp4")
    try writeVideo(
        to: screenURL,
        fileType: .mp4,
        width: outputWidth,
        height: outputHeight,
        bitRate: is1080p60 ? 24_000_000 : 4_500_000,
        previewFrameIndex: is1080p60 ? 348 : 174,
        previewURL: previewScreenURL
    ) { ctx, frame in
        if is1080p60 {
            ctx.scaleBy(x: 1.5, y: 1.5)
        }
        renderScreenFrame(ctx, frame: frame, trace: trace[frame], fonts: fonts)
    }

    if !is1080p60 {
        let webcamURL = outURL.appendingPathComponent("webcam.mov")
        try writeVideo(
            to: webcamURL,
            fileType: .mov,
            width: webcamWidth,
            height: webcamHeight,
            bitRate: 1_500_000,
            previewFrameIndex: 48, // 1.60 秒：自然讲解表情
            previewURL: previewWebcamURL
        ) { ctx, frame in
            renderWebcamFrame(ctx, frame: frame, fonts: fonts)
        }

        print("[素材] 已离线生成演示素材：")
        print("       - \(screenURL.path) (\(outputWidth)x\(outputHeight) @ \(fps)fps, \(totalFrames) 帧)")
        print("       - \(webcamURL.path) (\(webcamWidth)x\(webcamHeight) @ \(fps)fps, \(totalFrames) 帧)")
        print("       - \(traceURL.path) (\(trace.count) 行轨迹，2 次点击事件)")
    } else {
        print("[素材] 已离线生成 1080p60 基准素材：")
        print("       - \(screenURL.path) (\(outputWidth)x\(outputHeight) @ \(fps)fps, \(totalFrames) 帧)")
        print("       - \(traceURL.path) (\(trace.count) 行轨迹，2 次点击事件)")
    }
} catch {
    fputs("[错误] 生成离线演示素材失败：\(error.localizedDescription)\n", stderr)
    exit(1)
}
