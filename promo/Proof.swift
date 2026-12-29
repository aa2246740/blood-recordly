import Foundation
import CoreGraphics

extension Film {
    // 19 × 11 cells at 0.2 MB. The last retained cell is a half-cell.
    func blocks(_ t: Double) {
        p.slate("BALANCED COMPRESSION", "24 S AUTO-ZOOM    /    1080P60")
        let morph = ease(t,1.42,3.74)
        let lock = spring((t-2.41)*1.17)
        let fresh = t >= 2.41
        p.label(fresh ? "BALANCED   ·   FASTSTART" : "MULTI-CORE x264",108,279,28,steel)
        p.scope {
            p.zoom(fresh ? 0.84+0.16*lock : 1-0.1*morph,x:359,y:514)
            p.display(fresh ? "24.1" : "41.8",rect(91,359,499,260),fresh ? orange : silver,book,4)
            p.display("MB",rect(614,505,146,108),fresh ? hot : silver,book,4)
        }
        if fresh {
            p.scope {
                p.c.setAlpha(ease(t,2.4,3.12))
                p.label("−42%   /   3.10 s",111,714,41,hot)
                p.line(108,810,776,810,steel.dim(0.4))
                p.label("Recordly",110,885,29,steel)
                p.label("26.1 MB",771,885,29,silver,.right)
            }
        }
        let matrix = rect(879,288,910,526)
        p.stroke(matrix.insetBy(dx:-13,dy:-13),steel.dim(0.6))
        p.corners(matrix.insetBy(dx:-13,dy:-13),hot)
        let keep = mix(209,120.5,morph)
        for index in 0..<209 {
            let x = matrix.minX+Double(index % 19)*48
            let y = matrix.maxY-46-Double(index / 19)*48
            let fraction = sat(keep-Double(index))
            let pct = ease(t,Double(index)/230-0.26,Double(index)/230+0.14)
            let cell = rect(x+1,y+1,44,44)
            p.stroke(cell,steel.dim(0.28))
            if fraction > 0.001 {
                let lit = rect(x+1,y+1,44*fraction,44)
                let c = orange.dim(pct)
                let gain = 0.42+0.17*hash(index)+0.15*sin(Double(index%19)*0.4-t*3)
                p.gradient(lit,[c.dim(gain+0.21),c.dim(gain)])
                p.stroke(lit,c,1.4)
            }
        }
        p.label("41.8 MB",870,902,28,steel)
        p.line(1049,902,1618,902,steel.dim(0.45))
        p.line(1049,902,1049+569*morph,902,orange,2)
        p.circle(1049+569*morph,902,5,white)
        p.label("24.1 MB",1799,902,28,hot,.right)
    }

    func clarity(_ t: Double) {
        p.slate("TEXT CLARITY    /    LUMA RMSE", "STATIC CODE    /    LOWER IS BETTER")
        p.label("METAL-REC    /    BALANCED",101,273,28,silver)
        p.display("0.406",rect(87,348,703,251),orange,book,4)
        p.line(104,685,789,685,steel.dim(0.5))
        for i in 0..<2 {
            let y = 769+Double(i)*116
            p.label(i == 0 ? "Recordly" : "Legacy",104,y,33,steel)
            p.label(i == 0 ? "0.655" : "1.910",790,y,40,silver,.right)
        }
        let frame = rect(935,238,873,664)
        p.image(assets.codeCrop,frame)
        p.stroke(frame,ice.dim(0.61),1.5)
        p.corners(frame,silver,21,2)
        let x = 1170+259*ease(t,0.5,3.9)
        let y = 460+167*ease(t,1.0,4.5)
        let radius = 174+21*spring(t*1.25)
        p.scope {
            p.c.addEllipse(in:rect(x-radius,y-radius,2*radius,2*radius))
            p.c.clip()
            p.zoom(1.55+0.45*spring(t*0.8),x:x,y:y)
            p.image(assets.codeCrop,frame)
        }
        p.circle(x,y,radius+7,void,14)
        p.circle(x,y,radius+1,silver,2)
        p.circle(x,y,radius+10,hot,3)
        for i in 0..<96 {
            let theta = Double(i)*2*Double.pi/96 + t*0.14
            let outer = radius+(i.isMultiple(of:8) ? 31 : 20)
            let dx = cos(theta), dy = sin(theta)
            p.line(x+(radius+15)*dx,y+(radius+15)*dy,x+outer*dx,y+outer*dy,hot.dim(0.89),1.5)
        }
        p.label("2× CODE CROP    /    MULTI-CORE x264",1372,967,22,steel,.center,1)
        optics.light.y = 0.73
    }

    func viewport(_ i: Int, _ frame: CGImage) {
        let t = Double(i)/60
        let duration = Double(Cut.frame(Cut.finale)-Cut.frame(Cut.demo))/60
        let progress = t/duration
        let grow = spring(t*1.72)
        let width = 1536+32*grow
        let height = width*9/16
        let viewport = rect(960-width/2,540-height/2,width,height)
        let opening = ease(t,-0.04,0.29)
        let closing = ease(t,duration-0.17,duration)
        p.scope {
            let gate = height*(opening-closing)
            p.c.clip(to:rect(0,540-gate/2,1920,gate))
            p.image(frame,viewport)
        }
        let trim = viewport.insetBy(dx:-8,dy:-8)
        p.stroke(trim,steel.dim(0.65),1)
        p.stroke(viewport,ice,1.4)
        p.corners(trim,white,42,3)
        p.label("ANTICIPATION ZOOM 1.75×",171,51,25,silver)
        p.label("25% SAFE-ZONE FOLLOW",1748,51,25,silver,.right)
        p.circle(874,51,7,orange)
        p.label(String(format:"%.2f×",assets.motion[i].scale),907,51,30,hot)
        for sign in [-1.0,1.0] {
            let x = 960+sign*845
            for k in 0...60 {
                let y = 130+Double(k)*13.65
                let w = k.isMultiple(of:5) ? 18.0 : 7.0
                let color = Double(k)/60 <= progress ? ice : steel.dim(0.37)
                p.line(x,y,x+sign*w,y,color,1.5)
            }
        }
        let x = 560.0, w = 800.0
        p.label("SPRING CAMERA",171,1032,24,hot)
        p.label("BT.709   /   60 FPS",1748,1032,24,silver,.right)
        p.line(x,1032,x+w,1032,steel.dim(0.48),2)
        p.line(x,1032,x+progress*w,1032,orange,3)
        for click in Cut.clicks {
            let pos = x+w*Double(click)/60/duration
            p.circle(pos,1032,6,i >= click ? hot : steel)
            if i >= click && i < click+20 {
                let fade = Double(i-click)/20
                p.circle(pos,1032,7+22*fade,hot.dim(1-fade),2)
            }
        }
        p.line(x+progress*w,1020,x+progress*w,1044,white,3)
        optics.light.y = 0.23
        optics.scan.w = 0.25
    }
}
