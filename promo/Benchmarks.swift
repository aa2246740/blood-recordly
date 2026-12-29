import CoreGraphics
import Foundation

extension Film {
    func capture(_ t: Double, _ image: CGImage) {
        p.slate("60 HZ   /   LIVE CAPTURE", "M1 MACBOOK AIR    /    1080P60")
        let change = ease(t,2.54,3.48)
        let wipe = 178+790*change
        if change > 0 && change < 1 { optics.scan = SIMD4(Float(wipe),76,857,0.81) }
        if change < 1 {
            p.scope {
                p.c.clip(to:rect(0,wipe,864,1080-wipe))
                let frame = rect(102,317,720,405)
                p.label("SCREENCAPTUREKIT",102,253,27,silver)
                p.image(image,frame)
                p.stroke(frame,ice.dim(0.7),2)
                p.corners(frame,white)
                p.label("60.00 FPS",102,793,36,hot)
                p.label("METAL-REC",820,793,28,silver,.right)
            }
        }
        p.scope {
            p.c.clip(to:rect(0,156,864,wipe-156))
            p.c.translateBy(x:0,y:65*(1-spring((t-2.69)*1.18)))
            p.display("0",rect(77,230,284,406),orange)
            p.display("/",rect(391,337,89,292),hot)
            p.display("1,529",rect(498,428,335,191),silver,book,4)
            p.display("DROPPED FRAMES",rect(104,701,723,88),orange,book,12)
            p.line(105,849,828,849,steel.dim(0.5))
            p.label("3.98% CPU",105,917,35,silver.dim(ease(t,3.52,4.03)))
            p.label("0.713 RMSE",828,917,35,silver.dim(ease(t,4.42,4.96)),.right)
        }
        let names = ["METAL-REC","Recordly","macOS Capture"]
        let results = ["60.00 FPS","75 DROPPED · 18.8% CPU","68 DROPPED"]
        let x = 949.0, w = 871.0
        let time = max(0,t*Cut.beat*60)
        let advance = Int(floor(time))
        let current = fract(time)
        let head = x+w*0.84
        p.ruler(x,197,w,80,steel.dim(0.6))
        for i in 0..<3 {
            let y = 278+Double(i)*256
            let c = [orange,silver,steel][i]
            p.label(names[i],x,y,29,c)
            p.label(results[i],x+w,y,25,i == 0 ? hot : silver,.right)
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
        optics.light.z = Float(2.8*exp(-pow((t-3.35)*5,2)))
    }

    // The time axis is accelerated, but both encoders use the same clock.
    func race(_ t: Double, long: Bool) {
        let seconds = long ? [2.48,15.33] : [0.99,6.74]
        let span = long ? "24 S" : "8 S"
        let labels = long ? ["2.48 s","15.33 s"] : ["0.99 s","6.74 s"]
        let clock = max(0,t-0.18)/4.07 * seconds[1]
        let done = seconds[0]/seconds[1]*4.07+0.18
        p.slate("\(span) AUTO-ZOOM    /    1080P60", "M1 MACBOOK AIR    /    EXPORT")
        p.label("MULTI-CORE x264",109,231,27,steel,.left,3)
        p.scope {
            let lock = spring((t-done)*1.7)
            p.zoom(1+(1-lock)*0.045,x:453,y:396)
            let box = rect(98,300,677,250)
            p.display(labels[0],box,steel.dim(0.33),book,4)
            p.c.clip(to:rect(86,288,702*sat(clock/seconds[0]),282))
            p.display(labels[0],box,orange,book,4)
        }
        if long {
            p.label("580 FPS",108,614,33,hot)
        } else {
            p.label("6.8× FASTER",108,614,33,hot.dim(ease(t,done,done+0.38)))
        }
        for i in 0..<2 {
            let c = i == 0 ? orange : steel
            let progress = sat(clock / seconds[i])
            let y = 723+Double(i)*157
            p.label(i == 0 ? "METAL-REC" : "Recordly",107,y,26,c)
            p.label(labels[i],803,y,26,silver,.right)
            p.fill(rect(108,y+37,696,38),c.dim(0.11))
            let px = 696*progress
            if px > 0 {
                p.gradient(rect(108,y+37,px,38),[c.dim(0.46),c],horizontal:true)
                p.fill(rect(106+px,y+34,4,44),white)
            }
            press(x:1131+Double(i)*468, t:t, progress:progress, color:c,
                  name:i==0 ? "METAL-REC" : "Recordly")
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
        p.gradient(rect(x-30,138,60,y-138),[color.dim(0.4),void,color,color.dim(0.3),void,color.dim(0.85)],horizontal:true)
        p.gradient(rect(x-57,140,114,41),[void,color.dim(0.7),void],horizontal:true)
        p.line(x-57,178,x+57,178,color,2)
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
            p.label("DONE",x,532,34,void,.center,3)
        } else {
            let u = fract(t*1.75)
            p.line(a+13,y+17,a+w-13,y+17,white.dim(0.49+0.51*u),2)
        }
        p.label(name,x,943,29,progress >= 1 ? hot : silver,.center,1)
    }
}
