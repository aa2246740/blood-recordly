import CoreGraphics
import Foundation

final class Film {
    let p: Plates
    let assets: Inputs
    var optics = Optics()
    let frames: [Int]
    func needed(_ start: Double, _ end: Double) -> Int {
        (frames.last { $0 < Cut.frame(end) } ?? 0) - Cut.frame(start) + 1
    }
    var live: Player?
    var demo: Player?

    init(_ plates: Plates, media: URL, frames: [Int]) throws {
        self.frames = frames
        p = plates
        assets = try Inputs(media)
    }
    func draw(frame: Int) throws -> Optics {
        let b = Cut.elapsed(frame)
        optics = Optics()
        optics.camera.x = Float(frame)/60
        p.fill(rect(0,0,1920,1080),void)
        p.c.saveGState()
        defer { p.c.restoreGState() }
        switch frame {
        case ..<Cut.frame(Cut.tests): title(b, closing: false)
        case ..<Cut.frame(Cut.zero): bottleneck(b-Cut.tests)
        case ..<Cut.frame(Cut.memory): negative(b-Cut.zero, speed: false)
        case ..<Cut.frame(Cut.code): silicon(b-Cut.memory)
        case ..<Cut.frame(Cut.capture): scanner(b-Cut.code)
        case ..<Cut.frame(Cut.race):
            if live == nil { live = try Player(assets.root.appendingPathComponent("live_sample.mp4"), comparison: false, frames: needed(Cut.capture,Cut.race)) }
            let image = try live!.read(frame-Cut.frame(Cut.capture))
            capture(b-Cut.capture, image)
        case ..<Cut.frame(Cut.faster):
            live = nil
            let long = frame >= Cut.frame(Cut.longRace)
            race(b - (long ? Cut.longRace : Cut.race), long: long)
        case ..<Cut.frame(Cut.size): negative(b-Cut.faster, speed: true)
        case ..<Cut.frame(Cut.text): blocks(b-Cut.size)
        case ..<Cut.frame(Cut.demo): clarity(b-Cut.text)
        case ..<Cut.frame(Cut.finale):
            if demo == nil { demo = try Player(assets.root.appendingPathComponent("recordly_vs_metal_short.mp4"), comparison: true, frames: needed(Cut.demo,Cut.finale)) }
            let i = frame-Cut.frame(Cut.demo)
            viewport(i, try demo!.read(i))
        case ..<Cut.frame(Cut.endTitle):
            demo = nil
            hits(frame)
        default: title(b-Cut.endTitle, closing: true)
        }
        return optics
    }

    func title(_ b: Double, closing: Bool) {
        let entry = closing ? spring(b*1.65) : spring((b-1.46)*0.61)
        let rise = closing ? ease(b,0,0.5) : ease(b,1.1,2.48)
        let door = closing ? 2.0 : 1.1*ease(b,1,2.64)
        let horizon = closing ? 542.0 : 644.0
        let w = (closing ? 1500.0 : 1640.0) * (0.91 + 0.075*entry + 0.005*b)
        let h = (closing ? 324.0 : 376.0)*entry
        optics.camera.y = Float(horizon)
        optics.camera.z = Float(rise * (closing ? 0.54 : 1.07))
        optics.camera.w = Float(door)
        optics.scan.w = 0.22
        optics.light.y = 1.25
        optics.light.z = Float(2.0*(1-rise))
        optics.light.w = Float(closing ? 1-ease(b,5.39,5.98) : ease(b,0,0.68))
        p.scope {
            p.c.setAlpha(rise)
            p.display("METAL-REC",rect(960-w/2,horizon-12-h,w,h),Ink(0xFF5521),book,15)
        }
        for i in 0..<188 {
            let depth = hash(i+208)*hash(i+635)
            let age = fract(hash(i+10)+b*(0.035+0.058*depth))
            let x = hash(i+91)*1920+sin(b*0.8+Double(i))*24
            let y = horizon - age*(198+hash(i+70)*474)
            let light = rise * sin(.pi*age) * (0.32+0.62*hash(i+309))
            let color = i % 9 == 0 ? silver : (i % 3 == 0 ? hot : orange)
            p.circle(x,y,0.7+3.0*depth,color.dim(light))
            if depth > 0.52 { p.circle(x,y,2+depth*7,color.dim(light*0.12)) }
        }
        if closing {
            p.scope {
                p.c.setAlpha(ease(b,0.42,1.13))
                p.label("github.com/aa2246740/metal-rec",960,809,46,white,.center,1)
                p.label("NATIVE MACOS  ·  APPLE SILICON  ·  AGPL-3.0",960,918,23,steel,.center,3)
            }
        } else {
            let line = "SWIFT · METAL · RUST · APPLE SILICON"
            let lead = ease(b,1.94,2.52)*(1-ease(b,4.15,4.55))
            p.label("SCREEN RECORDING  ·  AUTO-ZOOM",960,151,28,silver.dim(lead),.center,4)
            let progress = ramp(b,4.61,6.91)
            let count = Int(progress*Double(line.count))
            let left = 960.0 - (Double(line.count)*(28*0.60205+4)-4)*0.5
            p.label(String(line.prefix(count)),left,151,28,silver,.left,4)
            if b > 4.56 && b < 7.5 && (count < line.count || fract(b*2.0)<0.5) {
                p.fill(rect(left+Double(count)*20.858,133,5,35),hot)
            }
            if b > 9.55 { optics.light.w = Float(1-ease(b,9.55,10)) }
        }
    }

    func negative(_ t: Double, speed: Bool) {
        p.fill(rect(0,0,1920,1080),flash)
        optics.light.x = 1
        optics.light.z = Float(6*exp(-t*6))
        p.scope {
            p.zoom(1 + 0.049*(1-spring(t*2.0)) - t*0.012)
            if speed {
                p.display("6.8×",rect(115,199,911,495),void,book,0)
                p.display("FASTER",rect(1090,362,700,322),void,book,10)
                p.label("8 S AUTO-ZOOM    /    MULTI-CORE x264    VS    RECORDLY",126,120,28,void,.left,2)
                p.line(126,782,1794,782,void,3)
                p.label("−84% ENERGY",126,884,63,void,.left,0)
                p.label("24 S   /   VIDEOTOOLBOX",1794,853,29,void,.right,2)
                p.label("25.6 J    VS    160.6 J",1794,918,35,void,.right,1)
            } else {
                p.display("ZERO",rect(99,281,768,518),void,book,6)
                p.display("COPY.",rect(964,281,856,518),void,book,6)
            }
        }
    }

    func hits(_ frame: Int) {
        let i = (0...3).last { frame >= Cut.frame(80+Double($0)) } ?? 0
        let t = Cut.elapsed(frame)-80-Double(i)
        let widths = [1090.0,1300,1000,1660]
        let h = i == 3 ? 300.0 : 393.0
        let color = [orange,silver,hot,orange][i]
        optics.light.z = Float(6*exp(-t*9))
        optics.scan.w = 0.24
        p.zoom(1 + 0.104*(1-spring(t*2)) + 0.06*ease(t,0.8,1))
        p.display(["SWIFT","METAL","RUST","OPEN SOURCE"][i],rect(960-widths[i]/2,540-h/2,widths[i],h),color,book,12)
        for j in 0..<4 {
            p.fill(rect(882+Double(j)*42,884,30,6),j <= i ? color : steel.dim(0.3))
        }
    }
}
