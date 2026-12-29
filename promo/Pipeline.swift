import Foundation
import CoreGraphics

extension Film {
    // Data bunches up against the constriction on alternate eighth notes.
    func bottleneck(_ t: Double) {
        p.slate("THE BOTTLENECK", "M1 MACBOOK AIR    /    1080P60")
        let jam = fract(t*2)
        let jolt = sin(t*112) * pow(jam,5)
        let unlock = spring(t*0.94)
        p.scope {
            p.c.setAlpha(ease(t,0,0.42))
            p.c.translateBy(x: -43*(1-unlock)+jolt*6, y: 0)
            p.label("RECORDLY    /    24 S AUTO-ZOOM",105,257,25,steel)
            p.display("15.33 s",rect(92,320,715,286),orange,book,1)
            p.display("WAIT",rect(100,650,529,192),silver,book,4)
        }
        let l = 939.0, r = 1814.0, y = 434.0
        p.label("FFMPEG PIPE",l,229,27,hot)
        p.label("7.96 GB RGBA COPY",r,229,27,silver,.right)
        p.ruler(l,278,r-l,80,steel.dim(0.6))
        let neck = 1482 + jolt*5
        for i in -7...7 {
            let offset = Double(i)*14
            let bend = abs(offset)
            let x = neck - 90 - bend*0.45
            let color = i.isMultiple(of: 2) ? hot : orange
            let phase = fract(hash(i+29)+t*1.5)
            let far = neck+28+bend*0.29
            p.line(x,y+offset,far,y+offset*0.13,color.dim(0.58),1.4)
            p.line(far,y+offset*0.13,r,y+offset*0.13,steel.dim(0.35))
            for j in 0..<13 {
                let a = (Double(j)+phase)/13
                let pos = mix(l,x,a)
                let alpha = ease(t,0.23+a,0.57+a)*(0.24+0.76*a)
                p.fill(rect(pos,y+offset-4,19+7*a,8),color.dim(alpha))
            }
            p.circle(x,y+offset,2.4,color)
        }
        for i in 0..<5 {
            let k = fract((Double(i)+floor(t*5)*0.22)/5)
            p.fill(rect(neck+67+k*238,y-11,25,22),silver.dim(0.33+0.5*k))
        }
        p.fill(rect(neck-3,y-118,6,236),white)
        p.line(l,610,r,610,steel.dim(0.5))
        p.label("ELECTRON    /    LIVE CAPTURE",l,695,25,steel)
        p.label("18.8% CPU",r,695,29,hot,.right)
        for j in 0..<78 {
            let x = l+Double(j)*11.25
            let high = j < Int(78 * 0.188 * sat(spring((t-1.6)*0.81)))
            p.fill(rect(x,746,8,90),high ? orange : steel.dim(0.19))
        }
        p.ruler(l,865,r-l,80,steel.dim(0.5))
        let jamX = 100 + 1720*ease(t,0,9)
        p.line(100,976,1820,976,steel.dim(0.38))
        p.line(100,976,jamX,976,orange,2)
        p.cross(jamX,976,hot,9)
        optics.light.z = Float(max(0,t-7)*abs(jolt)*4)
    }

    // Four die packages share a set of etched traces. A pulse goes all the
    // way across the board without ever returning to the host.
    func silicon(_ t: Double) {
        let labels = ["ScreenCaptureKit","NV12 IOSurface","Metal 2×2 Quad","Parallel x264 / VT"]
        let tags = ["SWIFT","NV12","2×2","x264"]
        let cy = 606.0
        p.scope {
            p.zoom(1.04-0.04*spring(t*0.8)+0.05*ease(t,4.43,4.9))
            p.display("UNIFIED MEMORY",rect(338,142,1244,156),silver,book,4)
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
                p.label(labels[k],x,836,28,color.dim(ease(time,0,0.4)),.center,0)
            }
            p.label("APPLE SILICON",960,975,21,steel,.center,5)
        }
        let head = 282+1356*ramp(t,0,1.32)
        p.line(282,384,1638,384,steel.dim(0.3))
        p.line(282,384,head,384,orange,2)
        for i in 0..<4 { p.circle(282+452*Double(i),384,6,hot) }
        p.circle(head,384,9,white)
    }

    func scanner(_ t: Double) {
        let fold = ease(t,2.16,2.92)
        let scale = mix(1.27,1.0,fold)
        let x = mix(398,931,fold)
        let y = mix(193,253,fold)
        let phase = fract(t*0.365)
        let scan = mix(90,989,phase)
        optics.scan = SIMD4(Float(scan),Float(x-82),Float(x+893*scale),0.62)
        let metal = [
            "kernel void compose_nv12(",
            "    texture2d<float, access::sample> srcY [[texture(0)]],",
            "    texture2d<float, access::sample> srcUV [[texture(1)]],",
            "    texture2d<float, access::write> outY [[texture(2)]],",
            "    texture2d<float, access::write> outUV [[texture(3)]],",
            "    // …",
            "    uint2 quad [[thread_position_in_grid]]) {",
            "    uint2 base = quad * 2;",
            "    float2 center = float2(base) + 1.0f;",
            "    // …",
            "    outUV.write(srcUV.read(quad), quad);",
            "}"
        ]
        let swift = ["encoder.setComputePipelineState(shader.pipeline)",
                     "encoder.dispatchThreads(grid, threadsPerThreadgroup: group)",
                     "encoder.endEncoding()"]
        p.scope {
            p.c.translateBy(x:x,y:y)
            p.c.scaleBy(x:scale,y:scale)
            p.label("Compose.metal",0,-55,23,ice)
            p.line(0,-26,865,-26,steel.dim(0.4))
            for (i, s) in metal.enumerated() {
                let pos = Double(i)*37
                let dist = abs(y+scale*pos-scan)
                let active = dist < 29
                let color = (i == 0 || i == 7 || i == 10) ? hot : silver
                if active { p.fill(rect(-9,pos-17,880,34),orange.dim(0.20)) }
                p.label(s,0,pos,24,color.dim(active ? 1 : (i==5 || i==9 ? 0.35 : 0.8)),.left,0,regular)
            }
            p.label("Compositor.swift",0,496,23,ice)
            p.line(0,523,865,523,steel.dim(0.4))
            for (i,s) in swift.enumerated() {
                p.label(s,0,557+Double(i)*37,24,i==1 ? hot : silver,.left,0,regular)
            }
        }
        if t >= 2.91 {
            p.scope {
                p.c.setAlpha(ease(t,2.91,3.29))
                p.c.translateBy(x: -50*(1-spring((t-2.91)*1.6)),y: 0)
                p.label("METAL GPU COMPOSITOR",111,225,27,silver,.left,2)
                p.display("2,586",rect(100,284,538,241),orange,book,3)
                p.display("FPS",rect(676,412,143,85),hot,book,2)
                p.line(108,585,816,585,steel.dim(0.42))
                p.c.setAlpha(ease(t,3.5,4))
                p.label("RUST SPRING CAMERA",111,666,27,silver,.left,2)
                p.display("0.8 ms",rect(103,724,533,166),silver,book,3)
            }
        }
    }
}
