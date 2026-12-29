import CoreGraphics
import Foundation

extension Film {
    func capture(_ t: Double, _ image: CGImage?) {
        heading(3,tr("60 帧录屏，零掉帧","60 FPS · ZERO DROPS"),"M1 MACBOOK AIR  ·  1080P60")
        let change = ease(t,3.18,4)
        let wipe = 173+814*change
        if change > 0 && change < 1 { optics.scan = SIMD4(Float(wipe),76,857,0.81) }
        if let image {
            p.scope {
                p.c.clip(to:rect(0,wipe,864,1080-wipe))
                let frame = rect(102,339,720,405)
                p.copy(tr("metal-rec 实时录屏","Live screen recording"),in:rect(103,213,715,78),
                       face:sans,size:48,ink:silver)
                p.image(image,frame)
                p.stroke(frame,ice.dim(0.7),2)
                p.corners(frame,white)
                p.label("60.00 FPS",102,826,41,hot)
                p.label("METAL-REC",820,826,32,silver,.right)
            }
        }
        p.scope {
            p.c.clip(to:rect(0,169,865,wipe-169))
            p.display("0",rect(92,229,254,360),orange)
            p.display("/",rect(383,329,85,252),hot)
            p.display("1,529",rect(496,386,335,191),silver,book,4)
            if chinese {
                p.copy("60 帧零掉帧",in:rect(98,636,730,144),face:song,size:134,ink:orange)
            } else {
                p.display("DROPPED FRAMES",rect(104,654,723,91),orange,book,12)
            }
            p.line(103,817,829,817,steel.dim(0.56))
            p.copy(tr("录屏仅占 3.98% CPU，演示更流畅","Just 3.98% CPU to keep your demo smooth"),
                   in:rect(103,857,734,97),face:sans,size:49,ink:silver)
        }
        let names = ["metal-rec","Recordly",tr("macOS 系统录屏","macOS Capture")]
        let results = [tr("60.00 帧/秒 · 零掉帧","60.00 FPS · ZERO DROPS"),
                       tr("掉 75 帧 · 18.8% CPU","75 DROPPED · 18.8% CPU"),tr("掉 68 帧","68 DROPPED")]
        let x = 949.0, w = 871.0
        let time = t*Cut.beat*Double(Cut.fps)
        let advance = Int(floor(time))
        let current = fract(time)
        let head = x+w*0.84
        p.ruler(x,202,w,80,steel.dim(0.6))
        for i in 0..<3 {
            let y = 279+Double(i)*256
            let c = [orange,silver,steel][i]
            p.copy(names[i],in:rect(x,y-27,334,54),face:sans,size:40,ink:c)
            p.copy(results[i],in:rect(x+340,y-25,w-340,50),face:sans,size:34,ink:i == 0 ? hot : silver,align:.right)
            let bounds = rect(x,y+52,w,116)
            p.fill(bounds,c.dim(0.034))
            p.stroke(bounds,c.dim(0.34))
            p.scope {
                p.c.clip(to:bounds.insetBy(dx:1,dy:1))
                for j in 0...82 {
                    let px = x+(Double(j)-current)*w/80
                    let dist = (head-px)/w
                    let gain = (0.22+0.78*ease(dist,0.88,0)) * (px < head ? 1 : 0.22)
                    let dropped = assets.gaps[i].contains(advance+j)
                    if dropped {
                        let pulse = exp(-abs(dist)*22)
                        p.fill(rect(px-1,y+52,11,116),void)
                        p.cross(px+3,y+110,orange.dim(0.9),4)
                        p.fill(rect(px-3,y+52,14,116),hot.dim(pulse*0.56))
                    } else {
                        let h = (j+advance).isMultiple(of:10) ? 110.0 : 86.0
                        p.fill(rect(px,y+110-h/2,6,h),c.dim(gain))
                    }
                }
            }
            p.line(head,y+39,head,y+182,i == 0 ? white : ice,3)
            p.circle(head,y+39,4,white)
        }
        p.ruler(x,1000,w,80,steel.dim(0.48),-1)
        optics.light.z = Float(1.5*exp(-pow((t-3.7)*5,2)))
    }

    func race(_ beat: Double, _ test: ExportRace) {
        let span = tr("8 秒自动跟镜","8s AUTO-ZOOM")
        let unit = tr(" 秒"," s")
        let values = [test.ours,test.recordly]
        let labels = values.map { String(format:"%.2f",$0) }
        let clock = test.elapsed(beat)
        heading(4,tr("极速导出","BLAZING EXPORT"),"M1 MACBOOK AIR  ·  1080P60")
        p.copy(span+tr("  ·  多核 x264","  ·  MULTI-CORE x264"),in:rect(106,204,706,61),
               face:medium,size:38,ink:silver)
        p.scope {
            let lock = spring((beat-test.firstLock)*1.7)
            p.zoom(1+(1-lock)*0.045,x:453,y:396)
            let box = rect(98,298,555,237)
            p.display(labels[0],box,steel.dim(0.4),book,4)
            p.copy(tr("秒","s"),in:rect(687,397,128,145),face:serif,size:154,ink:hot)
            p.c.clip(to:rect(86,288,584*sat(clock/test.ours),282))
            p.display(labels[0],box,orange,book,4)
        }
        let benefit = tr("导出快 6.8 倍","6.8× FASTER")
        p.copy(benefit,in:rect(106,566,704,86),face:sans,size:63,ink:hot.dim(ease(beat,test.launch,test.firstLock)))
        for i in 0..<2 {
            let c = i == 0 ? orange : steel
            let progress = sat(clock/values[i])
            let y = 724+Double(i)*154
            p.copy(i == 0 ? "metal-rec" : "Recordly",in:rect(107,y-28,330,56),face:sans,size:38,ink:c)
            p.copy(labels[i]+unit,in:rect(456,y-28,347,56),face:sans,size:38,ink:silver,align:.right)
            p.fill(rect(108,y+37,696,38),c.dim(0.11))
            let px = 696*progress
            if px > 0 {
                p.gradient(rect(108,y+37,px,38),[c.dim(0.46),c],horizontal:true)
                p.fill(rect(106+px,y+34,4,44),white)
            }
            press(x:1131+Double(i)*468,t:beat,progress:progress,color:c,name:i==0 ? "METAL-REC" : "Recordly")
        }
    }

    func press(x: Double, t: Double, progress: Double, color: Ink, name: String) {
        let bottom = 852.0, top = 235.0, w = 346.0
        let y = bottom-34-progress*(bottom-top-36)
        let a = x-w/2
        for s in [-1.0,1.0] {
            let rail = x+s*(w/2+15)
            p.line(rail,202,rail,bottom+20,color.dim(0.42),1)
            for i in 0...40 {
                let pos = 213+Double(i)*16
                p.line(rail,pos,rail+s*(i.isMultiple(of:5) ? 13 : 6),pos,steel.dim(0.54))
            }
        }
        p.gradient(rect(x-30,160,60,y-160),[color.dim(0.4),void,color,color.dim(0.3),void,color.dim(0.85)],horizontal:true)
        p.gradient(rect(x-57,160,114,33),[void,color.dim(0.7),void],horizontal:true)
        p.line(x-57,193,x+57,193,color,2)
        p.stroke(rect(a+10,y,w-20,bottom-y),color.dim(0.7),2)
        for j in 0..<38 {
            let row = bottom-Double(j+1)*15.3-3
            if row < y+18 { break }
            let alpha = 0.27+0.36*hash(j+81)
            p.fill(rect(a+16,row,w-32,12),color.dim(alpha))
            for k in 0..<11 {
                let u = hash(j*11+k)
                let length = 4+hash(j*3+k)*20
                p.fill(rect(a+18+u*(w-60),row+2,length,7),color.dim(0.38))
            }
        }
        for level in [y,bottom] {
            p.gradient(rect(a-2,level-15,w+4,30),[color,color.dim(0.5),void,color.dim(0.74)])
            p.stroke(rect(a-2,level-15,w+4,30),color,1.4)
            for s in [-1.0,1.0] {
                p.circle(x+s*153,level,6,void)
                p.circle(x+s*153,level,5,steel,1)
            }
        }
        if progress >= 1 {
            p.fill(rect(x-94,495,188,76),void)
            p.fill(rect(x-89,500,178,66),color)
            p.copy(tr("完成","DONE"),in:rect(x-81,504,162,56),face:chinese ? ping : mono,size:36,ink:void,align:.center,tracking:3)
        } else {
            let u = fract(t*1.75)
            p.line(a+13,y+17,a+w-13,y+17,white.dim(0.49+0.51*u),2)
        }
        p.label(name,x,943,29,progress >= 1 ? color : silver,.center,1)
    }
}

extension Film {
    func platforms(_ t: Double) {
        heading(4,tr("三台 Mac，实测导出速度","APPLE SILICON EXPORTS"),
                tr("自动跟镜 · 多核 x264","AUTO-ZOOM · MULTI-CORE x264"))
        let devices = [
            ("M1 Pro", tr("MacBook Pro · 10 核","MacBook Pro · 10 cores")),
            ("M5 Pro", tr("Cursor 云端 · 6 虚拟核","Cursor Cloud · 6 vCPUs")),
            ("M1 Air", tr("MacBook Air · 8 核","MacBook Air · 8 cores"))
        ]
        let headings = [tr("24 秒 · 1080p60","24s · 1080p60"),tr("8 秒 · 4K60","8s · 4K60")]
        // Same-revision cold-start medians. Keep the Air release check on its own line.
        let rates = [[1169, 280], [788, 189], [566, 105]]
        let seconds = [["1.23", "1.72"], ["1.83", "2.54"], ["2.54", "4.56"]]
        let notes = [
            [tr("均衡档  1.77 s","Balanced  1.77 s"),tr("均衡档  2.23 s","Balanced  2.23 s")],
            [tr("VT  282 fps · 比 M1 快逾 40%","VT  282 fps · 40%+ over M1"),""],
            ["v0.2.1   609 fps  ·  2.37 s","v0.2.1   113 fps  ·  4.25 s"]
        ]
        p.label("305f675",131,218,30,steel,.left,2)
        for j in 0..<2 {
            p.copy(headings[j],in:rect(588+Double(j)*634,185,555,64),face:sans,size:39,ink:silver)
        }
        for i in 0..<3 {
            let y = 270+Double(i)*210
            let tint = [orange,ice,steel][i]
            let progress = ease(t,0,0.95+Double(i)*0.17)
            p.gradient(rect(102,y,1716,192),[tint.dim(i == 0 ? 0.17 : 0.07),tint.dim(0.01)],horizontal:true)
            p.line(102,y,1818,y,tint.dim(0.4))
            p.fill(rect(102,y,5,192),tint)
            p.copy(devices[i].0,in:rect(133,y+20,390,94),face:sans,size:71,ink:i == 0 ? white : silver)
            p.copy(devices[i].1,in:rect(135,y+121,408,52),face:medium,size:31,ink:i == 0 ? hot : steel)
            for j in 0..<2 {
                let x = 588+Double(j)*634
                let value = rates[i][j]
                let fraction = Double(value)/Double(rates[0][j])
                let name = value == 1169 ? "1,169" : String(value)
                p.copy(name+" fps",in:rect(x,y+12,342,93),face:helvetica,size:i == 0 ? 83 : 67,
                       ink:i == 0 ? orange : silver)
                p.label(seconds[i][j]+" s",x+550,y+64,43,i == 0 ? white : silver,.right,0)
                p.fill(rect(x,y+111,550,5),steel.dim(0.17))
                let end = x+550*progress*fraction
                p.fill(rect(x,y+111,end-x,5),tint)
                p.circle(end,y+113.5,4.5,white)
                if !notes[i][j].isEmpty {
                    p.copy(notes[i][j],in:rect(x,y+125,552,54),face:medium,size:31,ink:i == 2 ? ice : silver)
                }
            }
        }
        p.copy(tr("三平台 216 轮交错实测  ·  M1 Air 另附 v0.2.1 复测",
                  "216 interleaved runs on 3 Macs  ·  M1 Air retested on v0.2.1"),
               in:rect(98,933,1724,86),face:medium,size:39,ink:white,align:.center)
        optics.light.y = 0.62
    }
}
