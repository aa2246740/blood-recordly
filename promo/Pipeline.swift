import Foundation
import CoreGraphics

extension Film {
    func bottleneck(_ t: Double) {
        let cards = [
            (tr("手动剪辑放大","Manual Zoom Edits"),
             tr("逐帧打关键帧，费时费力","Setting keyframes by hand takes time")),
            (tr("Electron 录屏掉帧","Electron Capture Lag"),
             tr("Recordly 占用 18.8% CPU，掉了 75 帧","Recordly · 18.8% CPU · 75 dropped frames")),
            (tr("导出干等 15 秒","15.33 s Export Wait"),
             tr("Recordly 导出 24 秒跟镜视频用时 15.33 秒","Recordly · 24s demo with auto-zoom"))
        ]
        p.scope {
            p.c.translateBy(x:0,y:31*(1-spring(t*0.93)))
            if chinese {
                p.copy("录个产品 Demo",in:rect(94,314,737,156),face:song,size:127,ink:silver)
                p.copy("不该这么折腾",in:rect(94,507,737,185),face:song,size:145,ink:orange)
            } else {
                p.display("Product demos",rect(95,323,724,128),silver,book,1)
                p.display("shouldn’t hurt.",rect(95,514,737,149),orange,book,1)
            }
            p.label("M1 MACBOOK AIR   /   1080P60",101,791,29,steel,.left,2)
        }
        for (i,card) in cards.enumerated() {
            let step = t-Double(i)*0.48
            let y = 149+Double(i)*269
            let x = 928.0
            p.scope {
                p.c.setAlpha(ease(step,-0.12,0.35))
                p.c.translateBy(x:34*(1-spring(step*1.4)), y:0)
                p.gradient(rect(x,y,886,220),[steel.dim(0.1),steel.dim(0.016)],horizontal:true)
                p.line(x,y,x+886,y,steel.dim(0.51))
                p.line(x,y,x+77,y,orange,3)
                p.copy(card.0,in:rect(x+32,y+23,825,68),face:sans,size:52,ink:white)
                p.copy(card.1,in:rect(x+32,y+104,825,49),face:medium,size:36,ink:silver)
                let left = x+33, baseline = y+185
                p.line(left,baseline,left+814,baseline,steel.dim(0.6),2)
                switch i {
                case 0:
                    for j in 0..<8 {
                        let px = left+Double(j)*113+10
                        p.scope {
                            p.c.translateBy(x:px,y:baseline)
                            p.c.rotate(by:.pi/4)
                            p.fill(rect(-7,-7,14,14),Double(j) <= t ? hot : steel)
                        }
                    }
                case 1:
                    for j in 0..<74 {
                        let missing = assets.gaps[1].contains(Int(max(0,step)*21)+j)
                        let px = left+Double(j)*11
                        if missing { p.cross(px+3,baseline,hot,5) }
                        else { p.fill(rect(px,baseline-11,6,22),steel.dim(0.75)) }
                    }
                default:
                    let progress = sat((step+0.25)/8)
                    let px = left+814*(progress+0.007*sin(23*step))
                    p.line(left,baseline,px,baseline,orange,8)
                    p.line(px,baseline-13,px,baseline+13,white,3)
                }
            }
        }
    }

    func silicon(_ t: Double) {
        let labels = chinese ? ["Swift 录屏","统一内存零拷贝","Metal GPU 合成","多核 x264 / 硬件编码"]
                             : ["Swift Capture","Unified Zero-Copy","Metal 2×2 GPU","Parallel x264 / VT"]
        let tags = ["SWIFT","NV12","2×2","x264"]
        let cy = 461.0
        let headline = tr("告别 Electron · 纯原生直连 Apple Silicon","NO ELECTRON · PURE APPLE SILICON")
        if chinese {
            p.copy(headline,in:rect(85,76,1750,139),face:song,size:102,ink:silver,align:.center)
        } else {
            p.display(headline,rect(112,91,1696,115),silver,book,8)
        }
        p.scope {
            p.zoom(1.025-0.025*spring(t*0.8),x:960,y:cy)
            for k in 0..<4 {
                let x = 282.0+Double(k)*452.0
                let time = t-Double(k)*0.44
                let color = k == 2 ? orange : ice
                for i in -6...6 {
                    let dy = Double(i)*13
                    let side = i < 0 ? -1.0 : 1.0
                    let a = x+108, b = a+37+abs(dy)*0.51
                    let out = cy+dy+side*33
                    let end = k == 3 ? 1950.0 : x+344
                    let stroke = color.dim(0.34)
                    p.line(a,cy+dy,b,cy+dy,stroke)
                    p.line(b,cy+dy,b+33,out,stroke)
                    p.line(b+33,out,end-43,out,stroke)
                    p.line(end-43,out,end-10,cy+dy,stroke)
                    p.line(end-10,cy+dy,end,cy+dy,stroke)
                    let pct = fract(t*1.5+Double(i)*0.15)
                    p.line(mix(b+33,end-43,pct),out,mix(b+33,end-43,min(1,pct+0.24)),out,
                           color.dim(ease(time,0,0.8)),2)
                    if k == 0 { p.line(0,cy+dy,x-108,cy+dy,stroke) }
                }
                p.scope {
                    p.c.setAlpha(ease(time,-0.18,0.4))
                    p.zoom(0.7+0.3*spring(time*1.3),x:x,y:cy)
                    let die = rect(x-110,cy-110,220,220)
                    p.gradient(die,[Ink(0x243449),void,Ink(0x0A141F)])
                    p.stroke(die,color,1.8)
                    p.corners(die,white,15,2.4)
                    for i in -9...9 {
                        let u = Double(i)*10.2
                        for sign in [-1.0,1.0] {
                            p.fill(rect(x+u-2,cy+sign*120-6,4,12),color.dim(0.72))
                            p.fill(rect(x+sign*120-6,cy+u-2,12,4),color.dim(0.72))
                        }
                    }
                    p.stroke(die.insetBy(dx:15,dy:15),color.dim(0.52))
                    if k == 2 {
                        for ox in [-1.0,1.0] {
                            for oy in [-1.0,1.0] {
                                let tile = rect(x+ox*41-37,cy+oy*41-37,74,74)
                                p.fill(tile,orange.dim(0.18))
                                p.stroke(tile,orange,2)
                                for j in 0..<8 {
                                    let u = tile.minX+8+Double(j)*8.25
                                    p.line(u,tile.minY+8,u,tile.maxY-8,orange.dim(0.52),2)
                                }
                            }
                        }
                    } else {
                        p.label(tags[k],x,cy,47,silver,.center,0)
                        p.line(x-53,cy+47,x+53,cy+47,color,2)
                    }
                }
                p.copy(labels[k],in:rect(x-211,637,422,75),face:sans,size:37,
                       ink:color.dim(ease(time,0,0.4)),align:.center)
            }
        }
        let head = 282+1356*ramp(t,0,1.32)
        p.line(282,271,1638,271,steel.dim(0.3))
        p.line(282,271,head,271,orange,2)
        for i in 0..<4 { p.circle(282+452*Double(i),271,6,hot) }
        p.circle(head,271,9,white)
        if t >= 1.9 && t < 4.6 {
            optics.scan = SIMD4(Float(mix(303,617,ease(t,1.9,4.6))),56,1864,0.7)
        }
        p.line(99,783,1821,783,steel.dim(0.45))
        p.line(960,833,960,968,steel.dim(0.45))
        let metrics = [tr("Metal 合成  2,586 帧/秒","METAL GPU  2,586 FPS"),
                       tr("Rust 弹簧运镜  0.8 毫秒","RUST CAMERA  0.8 ms")]
        for k in 0..<2 {
            let alpha = ease(t,1.33+Double(k),1.86+Double(k))
            p.copy(metrics[k],in:rect(85+Double(k)*902,838,846,123),face:sans,size:61,
                   ink:(k == 0 ? hot : silver).dim(alpha),align:.center)
        }
    }
}
