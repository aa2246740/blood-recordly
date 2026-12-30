import AppKit

/// 全屏半透明遮罩，拖拽框选录制区域。回调返回显示器局部坐标（点，左上角原点），取消返回 nil。
@MainActor
final class RegionPicker {
    private static var active: RegionPicker?
    private var window: NSWindow?
    private var completion: ((CGRect?) -> Void)?

    static func pick(on displayID: CGDirectDisplayID, completion: @escaping (CGRect?) -> Void) {
        active?.finish(nil)
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }) ?? NSScreen.main else { completion(nil); return }
        let picker = RegionPicker()
        picker.completion = completion
        active = picker
        picker.show(on: screen)
    }

    private func show(on screen: NSScreen) {
        let w = KeyableWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = .screenSaver
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        let view = RegionSelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.onDone = { [weak self] rect in self?.finish(rect) }
        w.contentView = view
        w.setFrame(screen.frame, display: true)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(view)
        window = w
    }

    private func finish(_ rect: CGRect?) {
        window?.orderOut(nil)
        window = nil
        let c = completion
        completion = nil
        Self.active = nil
        c?(rect)
    }
}

private final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class RegionSelectionView: NSView {
    var onDone: ((CGRect?) -> Void)?
    private var anchor: CGPoint?
    private var current: CGRect?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        current = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let a = anchor else { return }
        let p = convert(event.locationInWindow, from: nil)
        current = CGRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(p.x - a.x), height: abs(p.y - a.y))
            .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        anchor = nil
        if let r = current, r.width >= 32, r.height >= 32 {
            onDone?(r.integral)
        } else {
            current = nil
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onDone?(nil)                                  // Esc
        case 36, 76: onDone?(current?.integral ?? bounds)       // 回车：用当前框或整屏
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0, alpha: 0.45).setFill()
        bounds.fill()
        if let r = current {
            NSGraphicsContext.current?.compositingOperation = .clear
            r.fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            let path = NSBezierPath(rect: r.insetBy(dx: -1, dy: -1))
            path.lineWidth = 2
            NSColor(calibratedRed: 1, green: 0.675, blue: 0.267, alpha: 1).setStroke()
            path.stroke()
            drawLabel("\(Int(r.width)) × \(Int(r.height))", at: CGPoint(x: r.minX, y: max(4, r.minY - 30)))
        }
        let hint = L.t(
            "拖拽框选录制区域 · 松开确认 · Esc 取消 · 回车录全屏",
            "Drag to select area · Release to confirm · Esc to cancel · Return for full screen"
        )
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.white]
        let size = (hint as NSString).size(withAttributes: attrs)
        let box = CGRect(x: bounds.midX - size.width / 2 - 16, y: 60, width: size.width + 32, height: size.height + 16)
        NSColor(calibratedWhite: 0.08, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
        (hint as NSString).draw(at: CGPoint(x: box.minX + 16, y: box.minY + 8), withAttributes: attrs)
    }

    private func drawLabel(_ s: String, at p: CGPoint) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white]
        let size = (s as NSString).size(withAttributes: attrs)
        let box = CGRect(x: p.x, y: p.y, width: size.width + 16, height: size.height + 8)
        NSColor(calibratedWhite: 0.08, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        (s as NSString).draw(at: CGPoint(x: box.minX + 8, y: box.minY + 4), withAttributes: attrs)
    }
}
