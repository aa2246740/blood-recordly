import AVFoundation
import SwiftUI

/// 视频由 AVPlayerLayer 直接合成。相机平移和裁切在同一笔无隐式动画的图层更新中完成。
struct VideoSurface: NSViewRepresentable {
    var player: AVPlayer
    var frame: CGRect
    var radius: CGFloat

    final class Surface: NSView {
        let video = AVPlayerLayer()
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            video.videoGravity = .resize
            layer?.addSublayer(video)
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateNSView(_ surface: Surface, context: Context) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if surface.video.player !== player { surface.video.player = player }
        surface.layer?.cornerRadius = radius
        surface.video.frame = frame
        CATransaction.commit()
    }

    static func dismantleNSView(_ surface: Surface, coordinator: ()) { surface.video.player = nil }
}

struct LiveStageView: View {
    @ObservedObject var model: AppModel
    let project: StudioProject
    @ViewState private var wallpaper: CGImage?

    var body: some View {
        let canvas = project.canvasSize(source: model.sourceSize)
        ZStack {
            if let message = model.previewError {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.muted)
            } else if model.sourceDuration <= 0 {
                ProgressView()
            } else {
                GeometryReader { proxy in
                    let size = proxy.size
                    ZStack {
                        LinearGradient(colors: [Theme.color(project.top), Theme.color(project.bottom)],
                                       startPoint: .top, endPoint: .bottom)
                        if let wallpaper {
                            Image(decorative: wallpaper, scale: 1).resizable().scaledToFill()
                                .frame(width: size.width, height: size.height).clipped()
                        }
                        StageContents(project: project, canvas: canvas, size: size, source: model.sourceSize,
                                      playback: model.playback, plan: model.plan,
                                      selected: model.tab == .motion ? model.focus : nil, setFocus: model.setFocus)
                    }
                }
                .aspectRatio(canvas.width / canvas.height, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
                .shadow(color: .black.opacity(0.5), radius: 16, y: 7)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 28).padding(.vertical, 20)
        .task(id: project.wallpaperURL) {
            wallpaper = nil
            guard let url = project.wallpaperURL else { return }
            let image = await Task.detached {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil as CGImage? }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                kCGImageSourceThumbnailMaxPixelSize: 2560,
                                                kCGImageSourceCreateThumbnailWithTransform: true]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            if !Task.isCancelled { wallpaper = image }
        }
    }
}

private struct StageContents: View {
    let project: StudioProject
    let canvas: CGSize
    let size: CGSize
    let source: CGSize
    @ObservedObject var playback: Playback
    let plan: CameraPlan
    let selected: ManualFocus?
    let setFocus: (CGPoint) -> Void
    private var unit: CGFloat { size.width / canvas.width }

    var body: some View {
        let motion = plan.frame(at: playback.position)
        let zoom = CGFloat(motion.scale)
        let center = motion.cropCenter(for: project)
        let inset = project.videoInset(canvas: canvas, source: source)
        let width = max(1, size.width - 2 * inset.width * unit)
        let height = max(1, size.height - 2 * inset.height * unit)
        let radius = min(width / 2, height / 2, CGFloat(project.radius) * unit)
        let frame = CGRect(x: width * (0.5 - CGFloat(center.x) * zoom), y: height * (0.5 - CGFloat(center.y) * zoom),
                           width: width * zoom, height: height * zoom)
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .circular)
                .fill(.black).frame(width: width, height: height)
                .shadow(color: .black.opacity(Double(project.shadow) / 100), radius: size.width * 0.018, y: size.width * 0.007)
            ZStack(alignment: .topLeading) {
                VideoSurface(player: playback.video, frame: frame, radius: radius)
                if motion.cursor_visible != 0 {
                    pointer(motion, frame: frame)
                }
                if let selected {
                    Image(systemName: "scope").font(.system(size: 29, weight: .medium))
                        .foregroundStyle(Theme.orange).shadow(color: .black, radius: 2)
                        .position(x: frame.minX + frame.width * selected.x, y: frame.minY + frame.height * selected.y)
                }
            }
            .frame(width: width, height: height).clipped()
            .contentShape(Rectangle())
            .onTapGesture { location in
                NSApp.keyWindow?.makeFirstResponder(nil)
                guard selected != nil else { playback.toggle(); return }
                setFocus(CGPoint(x: (location.x - frame.minX) / frame.width, y: (location.y - frame.minY) / frame.height))
            }
            if project.activeWebcam != nil { webcam }
            captions
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func pointer(_ motion: CameraFrameC, frame: CGRect) -> some View {
        let cursorSize = max(13, size.width * 0.017 * CGFloat(motion.scale * motion.cursor_scale))
        if motion.click_age_ms >= 0 {
            let progress = min(1, CGFloat(motion.click_age_ms) / 400)
            let diameter = (24 + 58 * progress) * max(0.7, unit)
            Circle().fill(Theme.orange.opacity(0.2))
                .overlay(Circle().stroke(Theme.orange, lineWidth: 2.5))
                .frame(width: diameter, height: diameter)
                .opacity(1 - progress)
                .position(x: frame.minX + frame.width * CGFloat(motion.click_x),
                          y: frame.minY + frame.height * CGFloat(motion.click_y))
        }
        Image(systemName: "cursorarrow").resizable().aspectRatio(contentMode: .fit)
            .frame(height: cursorSize).foregroundStyle(.white).shadow(color: .black, radius: 1.5, y: 1)
            .offset(x: frame.minX + frame.width * CGFloat(motion.cursor_x),
                    y: frame.minY + frame.height * CGFloat(motion.cursor_y))
    }

    private var webcam: some View {
        let ratio = playback.cameraAspect
        let margin = (min(CGFloat(project.padding), min(canvas.width, canvas.height) / 4) + 16) * unit
        let width = max(1, min(size.width * 0.22, (size.height - 2 * margin) / ratio))
        let frame = CGRect(x: 0, y: 0, width: width, height: width * ratio)
        return VideoSurface(player: playback.camera, frame: frame, radius: 0)
            .frame(width: width, height: frame.height)
            .padding(margin).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .allowsHitTesting(false)
    }

    @ViewBuilder private var captions: some View {
        let text = project.captions.filter { $0.start <= playback.position && playback.position < $0.end }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
        if !text.isEmpty {
            let fontSize = max(10, size.width * 0.03)
            Text(text).font(.system(size: fontSize, weight: .medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, fontSize * 0.55).padding(.vertical, fontSize * 0.32)
                .background(Theme.ink.opacity(0.78), in: RoundedRectangle(cornerRadius: fontSize * 0.38))
                .frame(maxWidth: size.width * 0.9)
                .padding(.bottom, size.height * 0.05)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
        }
    }
}
