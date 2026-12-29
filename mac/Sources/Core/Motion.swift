import Foundation

/// 预览轨迹。硬件模式采用 Rust 规划的成片时间轴，兼容引擎保留原有整数公式。
/// 坐标单位是画面像素，每帧间隔为 1/fps。
struct MotionFrame: Equatable {
    var zoom: Int          // 100...400
    var focusX: Int
    var focusY: Int
    var cursorX: Int       // floor(smooth/256)
    var cursorY: Int
    var showPointer: Bool
    var clickAgeMs: Int?   // 有点击记录时的点击年龄
    var clickX: Int
    var clickY: Int
}

struct MotionTimeline {
    let width: Int
    let height: Int
    let fps: Int
    let frames: [MotionFrame]

    static let empty = MotionTimeline(width: 0, height: 0, fps: 30, frames: [])

    func frame(at seconds: Double) -> MotionFrame? {
        guard !frames.isEmpty, seconds.isFinite else { return nil }
        let i = Int((max(0, seconds) * Double(fps)).rounded(.down))
        return frames[min(i, frames.count - 1)]
    }

    /// 某一轴的裁剪：返回 (C, O)。
    static func crop(dimension d: Int, zoom z: Int, focus: Int) -> (Int, Int) {
        let c = max(1, d * 100 / max(100, z))
        let o = min(max(focus - c / 2, 0), d - c)
        return (c, o)
    }

    /// 自动缩放曲线：age 为点击后的毫秒数。
    static func autoZoom(param: Int, ageMs age: Int) -> Int {
        let a = max(0, min(age, 250, max(0, 1750 - age)))
        return 100 + (param - 100) * a * a * (750 - 2 * a) / 15_625_000
    }

    static func build(project p: StudioProject, trace: [TraceSample], width w: Int, height h: Int,
                      duration: Double, engine: RenderEngine = .rust) -> MotionTimeline {
        guard w >= 2, h >= 2, duration > 0 else { return .empty }
        let fps = max(1, min(60, p.fps))
        if engine == .metal {
            let count = max(1, Int(ceil(duration / p.speed * Double(fps) - 1e-6)))
            guard let track = try? CameraTrack.plan(project: p, trace: trace, end: p.start + duration,
                                                     count: count) else { return .empty }
            let motion = track.map { frame in
                MotionFrame(zoom: Int((frame.scale * 100).rounded()),
                            focusX: px(Double(frame.focus_x), w), focusY: px(Double(frame.focus_y), h),
                            cursorX: px(Double(frame.cursor_x), w), cursorY: px(Double(frame.cursor_y), h),
                            showPointer: frame.cursor_visible != 0,
                            clickAgeMs: frame.click_age_ms < 0 ? nil : Int(frame.click_age_ms),
                            clickX: px(Double(frame.click_x), w), clickY: px(Double(frame.click_y), h))
            }
            return MotionTimeline(width: w, height: h, fps: fps, frames: motion)
        }
        let count = min(Int((duration * Double(fps)).rounded(.up)) + 1, 60 * 60 * 6 * 60)
        var frames: [MotionFrame] = []
        frames.reserveCapacity(count)

        let hasTrace = !trace.isEmpty
        var idx = 0
        var rawX = 0, rawY = 0
        if let f = trace.first { rawX = px(f.x, w); rawY = px(f.y, h) }
        var initialized = false
        var sx = 0, sy = 0
        var clicked = false
        var clickTime = 0
        var clickX = 0, clickY = 0
        let sm = max(0, min(95, p.smoothing))

        for i in 0..<count {
            let t = i * 1000 / fps
            var clickNow = false
            while idx < trace.count && trace[idx].timeMs <= t {
                rawX = px(trace[idx].x, w); rawY = px(trace[idx].y, h)
                if trace[idx].click { clickNow = true; clickX = rawX; clickY = rawY }
                idx += 1
            }
            if clickNow { clicked = true; clickTime = t }
            if !initialized {
                sx = rawX * 256; sy = rawY * 256; initialized = true
            } else {
                sx = (sx * sm + rawX * 256 * (100 - sm) + 50) / 100
                sy = (sy * sm + rawY * 256 * (100 - sm) + 50) / 100
            }
            var z = 100
            var fx = rawX, fy = rawY
            var show = p.cursor && hasTrace
            let sec = Double(i) / Double(fps)
            if let m = p.manualFocus(at: sec) {
                z = p.zoom
                fx = px(m.x, w); fy = px(m.y, h)
                show = false
            } else if p.autoZoom && clicked {
                z = autoZoom(param: p.zoom, ageMs: t - clickTime)
                fx = clickX; fy = clickY
            }
            frames.append(MotionFrame(
                zoom: z, focusX: fx, focusY: fy, cursorX: sx / 256, cursorY: sy / 256,
                showPointer: show, clickAgeMs: clicked ? t - clickTime : nil, clickX: clickX, clickY: clickY))
        }
        return MotionTimeline(width: w, height: h, fps: fps, frames: frames)
    }

    private static func px(_ v: Double, _ d: Int) -> Int {
        min(d - 1, max(0, Int((v * Double(d)).rounded(.down))))
    }
}
