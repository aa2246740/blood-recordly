import CoreGraphics
import CoreText
import Foundation

let width = 1920
let height = 1080
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

struct Ink {
    let color: CGColor
    init(_ hex: Int, _ alpha: Double = 1) {
        let components = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
        color = CGColor(colorSpace: rgb, components: components + [CGFloat(alpha)])!
    }
    private init(_ c: CGColor) { color = c }
    func dim(_ f: Double) -> Ink { Ink(color.copy(alpha: color.alpha * sat(f))!) }
}
let void = Ink(0x04060A), orange = Ink(0xFF5A26), hot = Ink(0xFF964D)
let ice = Ink(0x58C4FF), silver = Ink(0xDCE8FA), white = Ink(0xFFF1D9)
let steel = Ink(0x87A2BE), flash = Ink(0xFF521B)
let book = "BodoniSvtyTwoITCTT-Book", bold = "BodoniSvtyTwoITCTT-Bold"
let mono = "Menlo-Bold", regular = "Menlo-Regular"
let song = "STSongti-SC-Black"
let ping = "PingFangSC-Semibold", pingMedium = "PingFangSC-Medium"
let helvetica = "HelveticaNeue-Bold", helveticaMedium = "HelveticaNeue-Medium"
enum Align { case left, center, right }
typealias Point = CGPoint
func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

private struct TypeKey: Hashable {
    let name, text: String
    let size, tracking: Double
}
final class Plates {
    let c: CGContext
    private var typeCache: [TypeKey: CTLine] = [:]
    init(_ data: UnsafeMutableRawPointer) throws {
        guard let context = CGContext(data: data, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: rgb, bitmapInfo: bitmap)
        else { throw StudioError("无法创建图形画布") }
        c = context
        c.translateBy(x: 0, y: 1080)
        c.scaleBy(x: 1, y: -1)
        c.setAllowsFontSmoothing(false)
        c.setShouldSubpixelQuantizeFonts(false)
        c.setShouldSubpixelPositionFonts(true)
        for name in [book, bold, mono, regular, song, ping, pingMedium, helvetica, helveticaMedium] {
            guard CTFontCopyPostScriptName(CTFontCreateWithName(name as CFString, 24, nil)) as String == name
            else { throw StudioError("缺少字体 \(name)") }
        }
    }
    func scope(_ draw: () -> Void) {
        c.saveGState()
        draw()
        c.restoreGState()
    }
    func zoom(_ factor: Double, x: Double = 960, y: Double = 540) {
        c.translateBy(x: x, y: y)
        c.scaleBy(x: factor, y: factor)
        c.translateBy(x: -x, y: -y)
    }
    func fill(_ r: CGRect, _ ink: Ink) {
        c.setFillColor(ink.color)
        c.fill(r)
    }
    func stroke(_ r: CGRect, _ ink: Ink, _ w: Double = 1) {
        c.setStrokeColor(ink.color)
        c.stroke(r, width: w)
    }
    func line(_ x: Double, _ y: Double, _ x2: Double, _ y2: Double, _ ink: Ink, _ w: Double = 1) {
        c.setStrokeColor(ink.color)
        c.setLineWidth(w)
        c.move(to: Point(x: x, y: y))
        c.addLine(to: Point(x: x2, y: y2))
        c.strokePath()
    }
    func circle(_ x: Double, _ y: Double, _ radius: Double, _ ink: Ink, _ w: Double = 0) {
        let r = rect(x-radius, y-radius, radius*2, radius*2)
        if w > 0 {
            c.setLineWidth(w)
            c.setStrokeColor(ink.color)
            c.strokeEllipse(in: r)
        } else {
            c.setFillColor(ink.color)
            c.fillEllipse(in: r)
        }
    }
    func gradient(_ r: CGRect, _ inks: [Ink], horizontal: Bool = false) {
        guard r.width > 0 && r.height > 0 else { return }
        scope {
            c.clip(to: r)
            let g = CGGradient(colorsSpace: rgb, colors: inks.map(\.color) as CFArray, locations: nil)!
            let target = horizontal ? Point(x: r.maxX, y: r.minY) : Point(x: r.minX, y: r.maxY)
            c.drawLinearGradient(g, start: r.origin, end: target, options: [])
        }
    }
    func cross(_ x: Double, _ y: Double, _ color: Ink, _ a: Double = 8) {
        line(x-a,y,x+a,y,color,1.5)
        line(x,y-a,x,y+a,color,1.5)
    }
    func corners(_ r: CGRect, _ ink: Ink, _ size: Double = 24, _ w: Double = 3) {
        for dx in [-1.0,1.0] {
            for dy in [-1.0,1.0] {
                let x = r.midX - dx*r.width/2, y = r.midY - dy*r.height/2
                line(x, y, x + dx*size, y, ink, w)
                line(x, y, x, y + dy*size, ink, w)
            }
        }
    }
    func ruler(_ x: Double, _ y: Double, _ length: Double, _ divisions: Int, _ ink: Ink, _ dir: Double = 1) {
        for i in 0...divisions {
            let px = x + length * Double(i) / Double(divisions)
            let h = i % 10 == 0 ? 22.0 : (i % 5 == 0 ? 13.0 : 6.0)
            line(px, y, px, y+dir*h, ink, i % 10 == 0 ? 2 : 1)
        }
    }
    private func typeset(_ text: String, _ face: String, _ size: Double, _ tracking: Double) -> CTLine {
        let key = TypeKey(name: face, text: text, size: size, tracking: tracking)
        if let cached = typeCache[key] { return cached }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(face as CFString, size, nil),
            NSAttributedString.Key(kCTKernAttributeName as String): tracking,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        for run in CTLineGetGlyphRuns(l) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let actual = attributes[kCTFontAttributeName] as! CTFont
            let name = CTFontCopyPostScriptName(actual) as String
            precondition(name == face, "字体替换 \(face) → \(name), \(text)")
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            precondition(!glyphs.contains(0), "字形缺失 \(face), \(text)")
        }
        if typeCache.count > 1800 { typeCache.removeAll(keepingCapacity: true) }
        typeCache[key] = l
        return l
    }
    func label(_ s: String, _ x: Double, _ y: Double, _ size: Double, _ color: Ink = silver,
               _ align: Align = .left, _ tracking: Double = 1, _ face: String = mono) {
        if s.isEmpty { return }
        let l = typeset(s, face, size, tracking)
        let length = CTLineGetTypographicBounds(l, nil, nil, nil) - tracking
        let start = align == .left ? x : (align == .center ? x-length/2 : x-length)
        scope {
            c.setFillColor(color.color)
            c.translateBy(x: start, y: y + size * 0.36)
            c.scaleBy(x: 1, y: -1)
            c.textMatrix = .identity
            c.textPosition = .zero
            CTLineDraw(l, c)
        }
    }

    // Fit the visible contour, including optical overshoot, instead of the font's em square.
    func display(_ s: String, _ r: CGRect, _ color: Ink = orange, _ face: String = book, _ kern: Double = -6) {
        guard r.width > 1, r.height > 1 else { return }
        precondition(s.unicodeScalars.allSatisfy { $0.value < 0x3000 }, "中文请用等比排版")
        let l = typeset(s, face, 300, kern)
        let b = CTLineGetBoundsWithOptions(l, .useGlyphPathBounds)
        scope {
            c.setFillColor(color.color)
            c.translateBy(x: r.minX, y: r.maxY)
            c.scaleBy(x: r.width / b.width, y: -r.height / b.height)
            c.textMatrix = .identity
            c.textPosition = Point(x: -b.minX, y: -b.minY)
            CTLineDraw(l, c)
        }
    }
    func image(_ image: CGImage, _ r: CGRect) {
        scope {
            c.translateBy(x: r.minX, y: r.maxY)
            c.scaleBy(x: 1, y: -1)
            c.interpolationQuality = .high
            c.draw(image, in: rect(0, 0, r.width, r.height))
        }
    }
    // Fit the ink bounds without changing the aspect ratio of any glyph.
    func copy(_ text: String, in box: CGRect, face: String, size: Double, ink: Ink,
              align: Align = .left, tracking: Double = 0) {
        let line = typeset(text, face, size, tracking)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let scale = min(1, box.width/bounds.width, box.height/bounds.height)
        let left = box.minX + (box.width-bounds.width*scale) * (align == .left ? 0 : align == .right ? 1 : 0.5)
        scope {
            c.setFillColor(ink.color)
            c.translateBy(x: left, y: box.midY + bounds.height*scale/2)
            c.scaleBy(x: scale, y: -scale)
            c.textMatrix = .identity
            c.textPosition = Point(x: -bounds.minX, y: -bounds.minY)
            CTLineDraw(line, c)
        }
    }
}
