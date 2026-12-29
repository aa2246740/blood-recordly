import CoreGraphics
import Foundation

enum Language: String { case zh, en }

final class Film {
    let p: Plates
    let assets: Inputs
    let language: Language
    let frames: [Int]
    var optics = Optics()
    private var live: Player?
    private var demo: Player?

    var chinese: Bool { language == .zh }
    var sans: String { chinese ? ping : helvetica }
    var medium: String { chinese ? pingMedium : helveticaMedium }
    var serif: String { chinese ? song : book }
    func tr(_ zh: String, _ en: String) -> String { chinese ? zh : en }

    init(_ plates: Plates, media: URL, frames: [Int], language: Language) throws {
        self.frames = frames
        self.language = language
        p = plates
        assets = try Inputs(media)
        guard assets.motion.count == Cut.demoFrames else { throw StudioError("跟镜数据与样片帧数不符") }
    }

    func draw(frame: Int) throws -> Optics {
        let b = Cut.elapsed(frame)
        optics = Optics()
        optics.camera.x = Float(frame)/Float(Cut.fps)
        p.fill(rect(0,0,1920,1080),void)
        p.c.saveGState()
        defer { p.c.restoreGState() }
        switch b {
        case ..<Cut.pain: title(b, closing: false)
        case ..<Cut.promise: bottleneck(b-Cut.pain)
        case ..<Cut.demo: negative(b-Cut.promise, speed: false)
        case ..<Cut.capture:
            // Hold the original first and last frames on either side of the full 8 s take.
            let index = min(Cut.demoFrames-1, max(0,frame-Cut.frame(Cut.playback)))
            if demo == nil {
                let last = frames.last { $0 < Cut.frame(Cut.capture) }!
                let n = min(Cut.demoFrames,max(1,last-Cut.frame(Cut.playback)+1))
                demo = try Player(assets.root.appendingPathComponent("recordly_vs_metal_short.mp4"),
                                  comparison: true, frames: n)
            }
            viewport(b-Cut.demo, index, try demo!.read(index))
        case ..<Cut.race:
            demo = nil
            var preview: CGImage?
            if b < Cut.result {
                if live == nil {
                    let last = frames.last { $0 < Cut.frame(Cut.result) }!
                    live = try Player(assets.root.appendingPathComponent("live_sample.mp4"),
                                      comparison: false, frames: last-Cut.frame(Cut.capture)+1)
                }
                preview = try live!.read(frame-Cut.frame(Cut.capture))
            } else { live = nil }
            capture(b-Cut.capture, preview)
        case ..<Cut.faster: race(b, b < Cut.longRace ? .short : .long)
        case ..<Cut.size: negative(b-Cut.faster, speed: true)
        case ..<Cut.text: blocks(b-Cut.size)
        case ..<Cut.silicon: clarity(b-Cut.text)
        case ..<Cut.finale: silicon(b-Cut.silicon)
        case ..<Cut.endTitle: hits(b-Cut.finale)
        default: title(b-Cut.endTitle, closing: true)
        }
        return optics
    }

    func heading(_ number: Int, _ text: String, _ detail: String = "") {
        let id = String(format: "%02d",number)
        let split = chinese ? 293.0 : 201.0
        p.copy(tr("卖点 \(id)",id),in:rect(101,52,split-141,68),
               face:chinese ? ping : mono,size:chinese ? 42 : 50,ink:orange)
        p.line(split,60,split,112,steel.dim(0.62),2)
        p.copy(text,in:rect(split+40,39,1250-split,92),face:sans,size:64,ink:silver)
        if !detail.isEmpty {
            p.copy(detail,in:rect(1310,46,506,80),face:medium,size:28,ink:steel,align:.right,tracking:1)
        }
        p.line(100,158,1820,158,steel.dim(0.46))
        p.line(100,158,split,158,orange,3)
    }

    func title(_ b: Double, closing: Bool) {
        let entry = closing ? spring(b*1.9) : spring((b-1.22)*0.7)
        let rise = closing ? ease(b,0,0.43) : ease(b,0.95,2.2)
        let door = closing ? 2.0 : 1.1*ease(b,0.85,2.35)
        let horizon = closing ? 471.0 : 557.0
        let w = (closing ? 1490.0 : 1628.0)*(0.91 + 0.075*entry + 0.0036*b)
        let h = (closing ? 310.0 : 343.0)*entry
        optics.camera.y = Float(horizon)
        optics.camera.z = Float(rise * (closing ? 0.66 : 0.87))
        optics.camera.w = Float(door)
        optics.scan.w = 0.22
        optics.light.y = 1.06
        optics.light.z = Float(1.8*(1-rise))
        optics.light.w = Float(closing ? 1-ease(b,5.53,5.98) : ease(b,0,0.52))
        p.scope {
            p.c.setAlpha(rise)
            p.display("METAL-REC",rect(960-w/2,horizon-12-h,w,h),orange,book,15)
        }
        for i in 0..<188 {
            let depth = hash(i+208)*hash(i+635)
            let age = fract(hash(i+10)+b*(0.035+0.058*depth))
            let x = hash(i+91)*1920+sin(b*0.8+Double(i))*24
            let y = horizon - age*(198+hash(i+70)*474)
            let light = rise * sin(.pi*age) * (0.32+0.62*hash(i+309))
            let color = i%9 == 0 ? silver : (i%3 == 0 ? hot : orange)
            p.circle(x,y,0.7+3.0*depth,color.dim(light))
            if depth > 0.52 { p.circle(x,y,2+depth*7,color.dim(light*0.12)) }
        }
        if closing {
            let fade = ease(b,0.12,0.62)
            p.copy(tr("Mac 原生产品演示录屏 · 自动跟镜","Native Mac Screen Recorder · Auto-Zoom"),
                   in:rect(96,671,1728,99),face:sans,size:70,ink:silver.dim(fade),align:.center)
            p.label("github.com/aa2246740/metal-rec",960,862,51,hot.dim(fade),.center,1)
            p.label("Swift · Metal · Rust · Apple Silicon · AGPL-3.0",960,973,28,steel.dim(fade),.center,1)
        } else {
            p.copy(tr("macOS 原生  ·  免费开源","NATIVE MACOS  ·  FREE & OPEN SOURCE"),
                   in:rect(180,73,1560,70),face:chinese ? ping : mono,size:36,
                   ink:silver.dim(rise),align:.center,tracking:3)
            let lock = spring((b-2.17)*0.97)
            let line = tr("专为产品 Demo 打造的 Mac 原生录屏神器","Native Mac Screen Recorder for Product Demos")
            p.copy(line,in:rect(98,773+41*(1-lock),1724,145),face:sans,size:93,
                   ink:white.dim(ease(b,2.13,2.84)),align:.center)
        }
    }

    func negative(_ t: Double, speed: Bool) {
        p.fill(rect(0,0,1920,1080),flash)
        optics.light.x = 1
        optics.light.z = Float(2.6*exp(-t*8))
        p.zoom(1+0.038*(1-spring(t*2))-0.005*t)
        if speed {
            let rows = [
                (tr("导出快 6.8 倍","6.8× FASTER"),tr("8 秒自动跟镜 · 多核 x264 对比 Recordly","8s Auto-Zoom · Multi-Core x264 vs Recordly")),
                (tr("能耗直降 84%","−84% ENERGY"),tr("24 秒硬件省电模式 · 25.6 J vs 160.6 J","24s · VideoToolbox · 25.6 J vs 160.6 J"))
            ]
            for (i,row) in rows.enumerated() {
                let y = 97.0+459*Double(i)
                if chinese {
                    p.copy(row.0,in:rect(110,y,1700,261),face:song,size:244,ink:void,align:.center)
                } else {
                    let w = i == 0 ? 1395.0 : 1520.0
                    p.display(row.0,rect(960-w/2,y+16,w,214),void,book,10)
                }
                p.copy(row.1,in:rect(90,y+279,1740,90),face:sans,size:52,ink:void,align:.center)
            }
            p.line(123,516,1797,516,void,3)
        } else {
            if chinese {
                p.copy("原生重构 · 一步到位",in:rect(102,270,1716,302),face:song,size:208,ink:void,align:.center)
            } else {
                p.display("BUILT NATIVE.",rect(113,260,1694,302),void,book,12)
            }
            p.copy(tr("点哪放哪  ·  零掉帧  ·  极速导出","AUTO-ZOOM  ·  ZERO DROPS  ·  6.8× FASTER"),
                   in:rect(110,673,1700,132),face:sans,size:77,ink:void,align:.center,tracking:1)
        }
    }

    func hits(_ b: Double) {
        let i = Int(b/Cut.card)
        let t = b-Double(i)*Cut.card
        let color = [orange,silver,hot,orange][i]
        optics.light.z = Float(2.7*exp(-t*9))
        optics.scan.w = 0.24
        p.zoom(1+0.055*(1-spring(t*2))+0.015*ease(t,0.84,1.48))
        if chinese {
            let words = ["Mac 原生录屏","点哪放哪","快 6.8 倍","免费开源"]
            p.copy(words[i],in:rect(118,297,1684,455),face:song,size:337,ink:color,align:.center,tracking:5)
        } else {
            let words = ["NATIVE MACOS","AUTO-ZOOM","6.8× FASTER","OPEN SOURCE"]
            let w = [1640.0,1500,1590,1660][i]
            p.display(words[i],rect(960-w/2,356,w,330),color,book,10)
        }
        for j in 0..<4 {
            p.fill(rect(882+Double(j)*42,884,30,6),j <= i ? color : steel.dim(0.3))
        }
    }
}
