import Foundation
import CoreGraphics

extension Film {
    func viewport(_ t: Double, _ i: Int, _ frame: CGImage) {
        let progress = Double(i)/Double(Cut.demoFrames-1)
        let w = 1392 + 62 * (1-ease(t,0,1.1))
        let h = w*9/16
        let viewport = rect(960-w/2,533-h/2,w,h)
        p.image(frame,viewport)
        optics.protect(viewport)
        let trim = viewport.insetBy(dx:-8,dy:-8)
        p.stroke(trim,steel.dim(0.65),1)
        p.stroke(viewport,ice,1.4)
        p.corners(trim,white,42,3)

        let split = chinese ? 296.0 : 195.0
        p.copy(tr("卖点 02","02"),in:rect(101,35,split-139,66),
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

    func clarity(_ t: Double) {
        heading(5,tr("代码清晰不糊","RAZOR-SHARP CODE & UI"),tr("静态代码 · 1080P60","STATIC CODE · 1080P60"))
        p.copy(tr("文字像原屏一样锐利","CODE & UI STAY CRISP"),in:rect(104,219,742,93),
               face:sans,size:70,ink:white)
        p.copy(tr("metal-rec  ·  均衡压缩","metal-rec  ·  Balanced"),in:rect(106,349,641,60),
               face:medium,size:36,ink:steel)
        p.display("0.406",rect(97,439,623,192),orange,book,4)
        p.copy(tr("亮度误差 RMSE 越低越清晰","Brightness error (RMSE) · Lower is better"),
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

extension Film {
    func blocks(_ t: Double) {
        heading(5,tr("三档原生导出","THREE EXPORT PRESETS"),"MP4  /  GIF")
        let glide = ease(t,0,8)
        let r = window(assets.sheet,center:Point(x:1249+5*glide,y:590-5*glide),
                       width:1100+48*glide,accent:orange,t:t)
        p.copy(tr("均衡档，体积更小","BALANCED MODE"),in:rect(100,201,529,77),
               face:sans,size:52,ink:white)
        p.copy(tr("对比极速多核档","Compared with Fast x264"),in:rect(102,286,518,52),
               face:medium,size:30,ink:steel)
        let data = [
            (tr("24 秒 · 1080p60","24s · 1080p60"),"24.1 MB","−42%",24.1/41.8),
            (tr("8 秒 · 4K60","8s · 4K60"),"14.1 MB","−55%",14.1/31.1)
        ]
        for (i,row) in data.enumerated() {
            let y = 374+Double(i)*242
            let morph = ease(t,0.37+Double(i)*0.4,1.7+Double(i)*0.4)
            p.copy(row.0,in:rect(102,y,507,42),face:medium,size:34,ink:silver)
            p.copy(row.1,in:rect(101,y+53,303,78),face:helvetica,size:73,ink:white)
            p.copy(row.2,in:rect(412,y+53,198,78),face:helvetica,size:66,ink:orange,align:.right)
            // Each 32 × 2 array represents the complete fast export for its own resolution.
            let cells = 64*mix(1,row.3,morph)
            for k in 0..<64 {
                let cell = rect(103+Double(k/2)*16,y+151+Double(k%2)*16,12,12)
                p.fill(cell,steel.dim(0.16))
                let fraction = sat(cells-Double(k))
                if fraction > 0 {
                    p.fill(rect(cell.minX,cell.minY,12*fraction,12),orange.dim(0.68+0.32*hash(k)))
                }
            }
        }
        p.copy(tr("1080p 对照 · Recordly 26.1 MB","1080p · Recordly 26.1 MB"),
               in:rect(102,850,507,57),face:medium,size:31,ink:steel)
        p.line(100,928,605,928,steel.dim(0.44))
        p.copy(tr("Faststart · 网页快速起播","Faststart for the web"),
               in:rect(102,947,513,64),face:sans,size:39,ink:hot)
        p.copy(tr("极速多核  /  均衡压缩  /  省电硬件","Fast x264   /   Balanced   /   Power-saving VT"),
               in:rect(r.minX,965,r.width,66),face:medium,size:35,ink:silver,align:.center)
    }
}
