import AppKit
import QuartzCore

/// 鼠标遥测：以 120Hz 轮询系统光标位置与按键状态（无需辅助功能权限），
/// 记录宿主时钟时间戳，录制结束后再与视频首帧对齐。
@MainActor
final class PointerTelemetry {
    private var timer: Timer?
    private var raw: [TraceBuilder.RawSample] = []
    private var lastButtons = 0
    private var lastPoint = CGPoint(x: -1, y: -1)
    private var lastWrite: Double = 0
    private var tick = 0
    private var rect: CGRect
    private let windowID: CGWindowID?

    /// rect：被录制内容在 Quartz 全局坐标中的位置（点）；窗口模式会跟随窗口移动。
    init(rect: CGRect, windowID: CGWindowID? = nil) {
        self.rect = rect
        self.windowID = windowID
    }

    var sampleCount: Int { raw.count }

    func start() {
        stop()
        raw.removeAll(keepingCapacity: true)
        raw.reserveCapacity(120 * 60 * 10)
        sample(force: true)
        let t = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample(force: false) }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func trace(videoStart: Double, duration: Double?) -> [TraceSample] {
        TraceBuilder.build(raw, videoStart: videoStart, duration: duration)
    }

    private func refreshWindowRect() {
        guard let windowID,
              let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = list.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: bounds) else { return }
        rect = r
    }

    private func sample(force: Bool) {
        tick += 1
        if windowID != nil && (force || tick % 30 == 0) { refreshWindowRect() }
        let now = CACurrentMediaTime()
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let q = CaptureGeometry.quartz(fromCocoa: NSEvent.mouseLocation, primaryScreenHeight: primaryHeight)
        let n = CaptureGeometry.normalize(point: q, in: rect)
        let buttons = NSEvent.pressedMouseButtons & 0b11
        let click = (buttons & ~lastButtons) != 0
        lastButtons = buttons
        let moved = abs(n.x - lastPoint.x) > 0.00001 || abs(n.y - lastPoint.y) > 0.00001
        // 只在移动、点击或每 100ms 心跳时写入，减小文件体积
        if force || click || moved || now - lastWrite >= 0.1 {
            raw.append(.init(host: now, x: n.x, y: n.y, click: click))
            lastPoint = n
            lastWrite = now
        }
    }
}
