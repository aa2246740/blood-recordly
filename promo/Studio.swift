import CoreGraphics
import Foundation

extension Plates {
    func rounded(_ r: CGRect, _ radius: Double, _ fill: Ink, rim: Ink, weight: Double = 1.5) {
        c.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
        c.setFillColor(fill.color)
        c.setStrokeColor(rim.color)
        c.setLineWidth(weight)
        c.drawPath(using: .fillStroke)
    }
}

extension Film {
    // The rim, shadow and labels live outside the photographed window.
    private func housing(_ r: CGRect, radius: Double, accent: Ink, t: Double) {
        let shell = r.insetBy(dx: -9, dy: -9)
        p.scope {
            p.c.setShadow(offset: CGSize(width: 0, height: 18), blur: 38, color: Ink(0, 0.94).color)
            p.rounded(shell, radius+9, Ink(0x0D1119), rim: steel.dim(0.47))
        }
        p.scope {
            let path = CGPath(roundedRect: shell, cornerWidth: radius+9, cornerHeight: radius+9, transform: nil)
            p.c.addPath(path)
            p.c.setLineWidth(3)
            p.c.replacePathWithStrokedPath()
            p.c.clip()
            let dx = shell.width * (0.19 + 0.15 * sin(t * 0.53))
            p.gradient(shell.insetBy(dx: -dx, dy: -2),
                       [steel.dim(0.22), accent, white, steel.dim(0.12), accent.dim(0.6), silver],
                       horizontal: true)
        }
        p.rounded(r.insetBy(dx: -2, dy: -2), radius+2, void, rim: accent.dim(0.44))
    }

    func window(_ image: CGImage, center: CGPoint, width: Double, accent: Ink, t: Double,
                dissolve: Double = 0) -> CGRect {
        let h = width * Double(image.height) / Double(image.width)
        let r = rect(center.x-width/2, center.y-h/2, width, h)
        housing(r, radius: width*0.012, accent: accent, t: t)
        if dissolve < 1 { p.image(image, r) }
        if dissolve > 0 {
            p.scope {
                p.c.setAlpha(dissolve)
                p.image(assets.inspector, r)
            }
        }
        optics.protect(r)
        optics.light.y = 0.63
        optics.scan.w = 0.5
        return r
    }

    private func tag(_ text: String, x: Double, y: Double, w: Double, color: Ink) {
        p.rounded(rect(x-w/2,y-36,w,72),36,Ink(0x0C131D),rim:color.dim(0.69))
        p.copy(text,in:rect(x-w/2+22,y-26,w-44,52),face:sans,size:35,ink:color,align:.center)
    }

    private func menuBar(_ t: Double) {
        let frame = rect(102,215,1716,78)
        p.rounded(frame,19,Ink(0x161E2B),rim:steel.dim(0.4))
        p.label("metal-rec",143,254,31,silver,.left,0,helvetica)
        p.copy(tr("文件     编辑     窗口     帮助","File     Edit     Window     Help"),
               in:rect(345,229,520,50),face:medium,size:27,ink:silver)
        let pulse = 0.5 + 0.5 * cos(2.7*t)
        p.circle(1472,254,29+4*pulse,orange.dim(0.1+0.1*pulse))
        p.circle(1472,254,17,white,3)
        p.circle(1472,254,10,orange)
        for i in 0..<4 {
            let h = 8+Double(i)*6
            p.fill(rect(1536+Double(i)*9,267-h,6,h),silver)
        }
        p.rounded(rect(1600,243,47,22),5,void,rim:silver,weight:2)
        p.fill(rect(1604,247,37,14),silver)
        p.fill(rect(1650,250,3,8),silver)
        p.label("9:41",1773,254,29,silver,.right,0,helveticaMedium)
    }

    func launch(_ t: Double) {
        let move = ease(t,0,0.89), leave = ease(t,6.37,7)
        let drift = ease(t,0.7,6.4)
        let w = 1420 + 54*drift - 114*leave
        let h = w*Double(assets.bar.height)/Double(assets.bar.width)
        let x = 960-113*(1-move)+23*(drift-0.5)-207.5*leave
        let y = 551+56*(1-move)-12*drift+36*leave
        let r = rect(x-w/2,y-h/2,w,h)
        // Two moving banks of titanium contour lines on the dark desktop.
        for i in 0..<32 {
            let j = Double(i), wave = 47*sin(t*0.52+j*0.055)
            p.c.move(to: Point(x:-5,y:385+13*j))
            p.c.addCurve(to: Point(x:1925,y:620-9*j),
                         control1: Point(x:570,y:210+22*j+wave),
                         control2: Point(x:1130,y:1080-16*j-wave))
            p.c.setStrokeColor(ice.dim((0.035+0.11*pow(cos(j*0.085+t*0.27),8))*(1-leave)).color)
            p.c.setLineWidth(1.5)
            p.c.strokePath()
        }
        p.scope {
            p.c.setAlpha(1-ease(t,6.04,6.46))
            heading(1,tr("常驻顶部状态栏，随时开录","ALWAYS-ON MENU BAR"),tr("桌面悬浮录制条","FLOATING HUD"))
            menuBar(t)
            p.line(1472,295,1472,r.minY-18,orange.dim(0.8),2)
            p.circle(1472,r.minY-18,5,hot)
            p.copy(tr("点一下，呼出悬浮条","Click to show the HUD"),
                   in:rect(877,344,565,70),face:medium,size:35,ink:silver,align:.right)
            let tags = [tr("自由拖动","Drag Anywhere"),tr("全屏 / 窗口 / 框选","Screen / Window / Area"),
                        tr("不挡下方点击","Zero Air-Wall")]
            for i in 0..<3 {
                let anchor = r.minX + [0.036,0.165,0.89][i]*w
                let cx = [396.0,960,1524][i]
                let start = r.maxY+20
                p.circle(anchor,start,5,hot)
                p.line(anchor,start,anchor,692,orange.dim(0.75),2)
                p.line(anchor,692,cx,749,orange.dim(0.75),2)
                tag(tags[i],x:cx,y:785,w:i == 1 ? 476 : 370,color:i == 1 ? white : hot)
            }
            p.copy(tr("悬浮条下方的窗口，照常点、照常拖。","Click and drag right below the bar."),
                   in:rect(150,896,1620,78),face:medium,size:44,ink:silver,align:.center)
        }
        let expansion = ease(t,6.49,7)
        housing(r.insetBy(dx:0,dy:-(362-h)*0.5*expansion),
                radius:mix(h/2,23,expansion), accent:orange, t:t)
        p.scope {
            p.c.setAlpha(move*(1-expansion))
            p.image(assets.bar,r)
        }
        optics.protect(r)
        optics.scan.w = 0.34
        optics.light.y = 0.7
    }

    func studio(_ t: Double, editing: Bool) {
        let arrive = editing ? 1.0 : ease(t,0,0.58)
        let dive = editing ? ease(t,6.32,7) : 0
        let drift = ease(t,0,7)
        let w = 1360+48*drift+46*dive
        let center = Point(x: 764-10*drift+206*dive, y: 575-8*drift-34*dive)
        let turn = Cut.inspector-Cut.editor
        let dissolve = editing ? ease(t,turn-0.28,turn+0.28) : 0
        let tint = editing ? ice : orange
        if arrive < 1 {
            let h = mix(362, w*0.625, arrive)
            housing(rect(center.x-w/2,center.y-h/2,w,h),radius:mix(23,w*0.012,arrive),accent:tint,t:t)
            let image = rect(center.x-h*0.8,center.y-h/2,h*1.6,h)
            p.c.setAlpha(arrive)
            p.image(assets.picker,image)
            optics.protect(image)
            return
        }
        let r = window(editing ? assets.editor : assets.picker, center:center, width:w,
                       accent:tint, t:t, dissolve:dissolve)
        let header = editing ? tr("60 帧实时剪辑工作台","TRUE 60 FPS LIVE STUDIO")
                             : tr("看缩略图选窗口，一键开录","LIVE WINDOW THUMBNAILS")
        let detail = editing ? tr("AVPlayer 即时预览","INSTANT AVPLAYER PREVIEW")
                             : tr("麦克风与系统声同步录制","ONE-CLICK CAPTURE")
        let titles = editing
            ? [dissolve < 0.5 ? tr("渐变与壁纸","Gradients") : tr("自动跟镜","Auto-Follow"),
               tr("即时预览","Live Preview"),tr("三轨时间线","3-Track Timeline")]
            : [tr("三种录制范围","Capture Area"),tr("实时缩略图","Live Preview"),tr("一键开录","One Click")]
        let notes = editing
            ? [dissolve < 0.5 ? tr("12 款渐变可选","12 presets + wallpaper") : tr("点击放大 1.85 倍","1.85× click zoom"),
               tr("边调边看效果","Instant styling"),tr("视频 · 放大 · 字幕","Video · Zoom · Captions")]
            : [tr("屏幕 · 窗口 · 框选","Screen · Window · Area"),tr("选中要录的窗口","Pick a window"),
               tr("麦克风 + 系统声","Mic + system audio")]
        p.scope {
            let intro = editing ? 1.0 : ease(t,0.58,0.88)
            p.c.setAlpha(intro * (editing ? 1-ease(t,6.04,6.32) : 1))
            let split = chinese ? 279.0 : 180.0
            p.copy(tr(editing ? "卖点 02" : "卖点 01", editing ? "02" : "01"),
                   in:rect(76,37,split-115,65),face:chinese ? ping : mono,size:43,ink:orange)
            p.line(split,42,split,96,steel.dim(0.6),2)
            p.copy(header,in:rect(split+39,23,1295-split,92),face:sans,size:61,ink:silver)
            p.copy(detail,in:rect(1358,39,486,60),face:medium,size:31,ink:steel,align:.right)
            for i in 0..<3 {
                let y = r.minY + r.height*(editing ? [0.24,0.55,0.873] : [0.177,0.516,0.918])[i]
                let color = i == 0 ? hot : ice
                p.line(r.maxX+15,y,1516,y,color.dim(0.8),2)
                p.circle(r.maxX+15,y,5,color)
                tag(titles[i],x:1684,y:y,w:336,color:color)
                p.copy(notes[i],in:rect(1500,y+46,368,45),face:medium,size:27,ink:silver,align:.center)
            }
        }
    }
}
