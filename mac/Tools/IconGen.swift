// 构建期工具：用 CoreGraphics 绘制「双镜」应用图标并输出 .iconset。
// 设计：深墨蓝圆角方块，两枚错位的镜片圆环（冷蓝与暖橙），交叠处为柔和亮区。
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func render(size px: Int) -> CGImage {
    let s = CGFloat(px)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)
    ctx.setShouldAntialias(true)

    // 圆角方块（macOS 图标网格：824 内容，四周 100 留白）
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(color(0x141833))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let bg = CGGradient(colorsSpace: cs, colors: [color(0x262C5C), color(0x0F1124)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // 顶部微光
    let glow = CGGradient(colorsSpace: cs, colors: [color(0xFFFFFF, 0.10), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 900), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 900), endRadius: 520, options: [])

    let r: CGFloat = 205
    let left = CGPoint(x: 400, y: 512)
    let right = CGPoint(x: 624, y: 512)
    let leftCircle = CGPath(ellipseIn: CGRect(x: left.x - r, y: left.y - r, width: 2 * r, height: 2 * r), transform: nil)
    let rightCircle = CGPath(ellipseIn: CGRect(x: right.x - r, y: right.y - r, width: 2 * r, height: 2 * r), transform: nil)

    // 镜片内部淡填充
    ctx.addPath(leftCircle); ctx.setFillColor(color(0x7C8CFF, 0.16)); ctx.fillPath()
    ctx.addPath(rightCircle); ctx.setFillColor(color(0xFFAC44, 0.14)); ctx.fillPath()

    // 交叠区域
    ctx.saveGState()
    ctx.addPath(leftCircle); ctx.clip()
    ctx.addPath(rightCircle)
    ctx.setFillColor(color(0xF4F1FF, 0.30))
    ctx.fillPath()
    ctx.restoreGState()

    // 圆环
    ctx.setLineWidth(46)
    ctx.addPath(leftCircle); ctx.setStrokeColor(color(0x8C9BFF)); ctx.strokePath()
    ctx.addPath(rightCircle); ctx.setStrokeColor(color(0xFFAC44)); ctx.strokePath()

    // 右镜片中心的小光标点
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillEllipse(in: CGRect(x: right.x + 40 - 26, y: right.y - 40 - 26, width: 52, height: 52))
    ctx.setStrokeColor(color(0x182335)); ctx.setLineWidth(10)
    ctx.strokeEllipse(in: CGRect(x: right.x + 40 - 31, y: right.y - 40 - 31, width: 62, height: 62))
    ctx.restoreGState()

    return ctx.makeImage()!
}

func writePNG(_ img: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("写入失败 \(url.path)") }
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    writePNG(render(size: base), to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(render(size: base * 2), to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
// 额外导出一张预览图
writePNG(render(size: 512), to: out.deletingLastPathComponent().appendingPathComponent("AppIcon-preview.png"))
print("图标已生成：\(out.path)")
