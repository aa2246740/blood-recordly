import Foundation
import CoreGraphics

extension Film {
    func viewport(_ t: Double, _ i: Int, _ frame: CGImage) {
        let progress = Double(i)/Double(Cut.demoFrames-1)
        let grow = ease(t,0,1.74)
        let w = 1392-80*(1-grow)
        let h = w*9/16
        let viewport = rect(960-w/2,533-h/2,w,h)
        p.scope {
            let gate = h*ease(t,-0.15,1.37)
            p.c.clip(to:rect(0,533-gate/2,1920,gate))
            p.image(frame,viewport)
        }
        let trim = viewport.insetBy(dx:-8,dy:-8)
        p.stroke(trim,steel.dim(0.65),1)
        p.stroke(viewport,ice,1.4)
        p.corners(trim,white,42,3)

        let split = chinese ? 296.0 : 195.0
        p.copy(tr("卖点 01","01"),in:rect(101,35,split-139,66),
               face:chinese ? ping : mono,size:chinese ? 42 : 50,ink:orange)
        p.line(split,37,split,98,steel.dim(0.66),2)
        p.copy(tr("点哪放哪，自动平滑跟镜","CLICK-TO-ZOOM · SMOOTH AUTO-FOLLOW"),
               in:rect(split+39,25,1378-split,83),face:sans,size:61,ink:silver)

        let pill = CGPath(roundedRect:rect(1461,31,357,74),cornerWidth:37,cornerHeight:37,transform:nil)
        p.c.addPath(pill)
        p.c.setFillColor(orange.dim(0.12).color)
        p.c.setStrokeColor(orange.dim(0.77).color)
        p.c.setLineWidth(1.7)
        p.c.drawPath(using:.fillStroke)
        p.copy(tr("实时缩放","LIVE ZOOM"),in:rect(1480,42,161,52),face:sans,size:28,ink:hot,align:.center)
        p.label(String(format:"%.2f×",assets.motion[i].scale),1722,68,39,white,.center,0)
        for sign in [-1.0,1.0] {
            let x = 960+sign*799
            for k in 0...60 {
                let y = 166+Double(k)*12.2
                let length = k.isMultiple(of:5) ? 24.0 : 10
                let color = Double(k)/60 <= progress ? ice : steel.dim(0.41)
                p.line(x,y,x+sign*length,y,color,1.5)
            }
            let y = 166+732*progress
            p.line(x-13,y,x+13,y,white,3)
            for click in Cut.clicks {
                let py = 166+732*Double(click)/Double(Cut.demoFrames-1)
                p.circle(x,py,6,i >= click ? hot : steel)
                if i >= click && i < click+27 {
                    let f = Double(i-click)/27
                    p.circle(x,py,7+41*f,hot.dim(1-f),3)
                }
            }
        }
        let copy = [
            tr("点击之前，镜头就已自动推近","Auto-zoom starts before you click"),
            tr("移动指针，镜头平滑跟随","Move the cursor — the camera follows"),
            tr("操作结束自动拉回全景，无需手动剪辑","It zooms back out — no manual edits")
        ]
        let stage = i < Cut.clicks[0] ? 0 : i < Cut.clicks[1] ? 1 : 2
        let since = Double(i-[0,Cut.clicks[0],Cut.clicks[1]][stage])/30
        let offset = stage == 0 ? 0 : 12*(1-spring(since*1.7))
        p.copy(copy[stage],in:rect(112,950+offset,1696,99),face:sans,size:60,ink:white,align:.center)
        optics.light.y = 0.26
        optics.scan.w = 0.24
    }

    // 19 × 11 cells at 0.2 MB. The last retained cell is a half-cell.
    func blocks(_ t: Double) {
        heading(4,tr("轻巧高清","COMPACT & WEB-READY"),tr("24 秒自动跟镜 · 1080P60","24s AUTO-ZOOM · 1080P60"))
        let morph = ease(t,1.6,3.79)
        let lock = spring((t-2.68)*1.17)
        let fresh = t >= 2.68
        let mode = fresh ? tr("均衡压缩","BALANCED") : tr("极速导出","FAST EXPORT")
        p.copy("metal-rec  ·  "+mode,in:rect(103,222,716,74),face:medium,size:41,ink:silver)
        p.scope {
            p.zoom(fresh ? 0.84+0.16*lock : 1-0.10*morph,x:359,y:488)
            p.display(fresh ? "24.1" : "41.8",rect(93,337,498,227),fresh ? orange : silver,book,4)
            p.display("MB",rect(618,464,146,94),fresh ? hot : silver,book,4)
        }
        let detail = ease(t,2.67,3.08)
        p.copy(tr("体积直降 42%","42% SMALLER"),in:rect(102,598,688,103),face:sans,size:73,ink:hot.dim(detail))
        p.copy(tr("3.10 秒导出 · 支持网页快速起播","3.10 s EXPORT · WEB FASTSTART"),
               in:rect(105,716,692,70),face:medium,size:42,ink:silver.dim(detail))
        p.line(106,839,776,839,steel.dim(0.42))
        p.copy("Recordly",in:rect(105,878,340,67),face:sans,size:39,ink:steel)
        p.label("26.1 MB",771,911,40,silver,.right)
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
        heading(5,tr("代码清晰不糊","RAZOR-SHARP TEXT"),tr("静态代码 · 1080P60","STATIC CODE · 1080P60"))
        p.copy(tr("文字像原屏一样锐利","CODE & UI STAY CRISP"),in:rect(104,219,742,93),
               face:sans,size:70,ink:white)
        p.copy(tr("metal-rec  ·  均衡压缩","metal-rec  ·  Balanced"),in:rect(106,349,641,60),
               face:medium,size:36,ink:steel)
        p.display("0.406",rect(97,439,623,192),orange,book,4)
        p.copy(tr("亮度误差越低，文字越清晰","Brightness error (RMSE) · Lower is better"),
               in:rect(105,661,707,61),face:sans,size:41,ink:hot)
        p.line(104,768,789,768,steel.dim(0.5))
        for i in 0..<2 {
            let y = 843+Double(i)*99
            p.copy(i == 0 ? "Recordly" : tr("旧版","Legacy"),in:rect(104,y-36,365,72),face:sans,size:38,ink:steel)
            p.label(i == 0 ? "0.655" : "1.910",790,y,40,silver,.right)
        }
        let frame = rect(935,238,873,664)
        p.image(assets.codeCrop,frame)
        p.stroke(frame,ice.dim(0.61),1.5)
        p.corners(frame,silver,21,2)
        let x = 1190+197*ease(t,0.4,7.1)
        let y = 490+133*ease(t,1.0,7.5)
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
        p.copy(tr("2× 实拍代码放大 · 多核 x264","2× REAL CODE CROP · MULTI-CORE x264"),
               in:rect(933,935,879,67),face:medium,size:33,ink:silver,align:.center)
        optics.light.y = 0.68
    }
}
