import AppKit
import AVFoundation
import Combine

/// 播放器拥有主时钟。逐帧变化只通知舞台、时间码和指针，不让整个编辑器重绘。
@MainActor
final class Playback: NSObject, ObservableObject {
    let video = AVPlayer()
    let camera = AVPlayer()
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var cameraAspect = 0.75
    private var cameraSizeTask: Task<Void, Never>?
    private var link: CADisplayLink?
    private var start = 0.0
    private var end = 0.0
    private var speed = 1.0
    private var cameraURL: URL?
    private var pendingSeek: CMTime?
    private var seeking = false
    private var lastCameraCheck = 0.0

    override init() {
        super.init()
        video.actionAtItemEnd = .pause
        camera.isMuted = true
        video.automaticallyWaitsToMinimizeStalling = false
        camera.automaticallyWaitsToMinimizeStalling = false
    }

    func load(_ project: StudioProject?) {
        pause()
        pendingSeek = nil
        seeking = false
        video.replaceCurrentItem(with: project.map { AVPlayerItem(url: $0.inputURL) })
        camera.replaceCurrentItem(with: nil)
        cameraSizeTask?.cancel()
        cameraURL = nil
        position = project?.start ?? 0
        end = 0
    }

    func configure(_ project: StudioProject, duration: Double) {
        start = project.start
        end = project.effectiveEnd(duration: duration)
        video.isMuted = !project.audio
        if cameraURL != project.activeWebcam {
            cameraURL = project.activeWebcam
            cameraSizeTask?.cancel()
            if let cameraURL {
                cameraSizeTask = Task {
                    let size = await MediaProbe.probe(cameraURL).size
                    guard !Task.isCancelled, size.width > 0 else { return }
                    cameraAspect = size.height / size.width
                }
            }
            camera.replaceCurrentItem(with: cameraURL.map { AVPlayerItem(url: $0) })
            camera.seek(to: time(position), toleranceBefore: .zero, toleranceAfter: .zero)
            if playing { camera.playImmediately(atRate: Float(speed)) }
        }
        if speed != project.speed {
            speed = project.speed
            if playing { play() }
        }
        guard end > start else { return }
        video.currentItem?.forwardPlaybackEndTime = time(end)
        if position < start || position >= end { seek(position) }
    }

    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60000) }

    // 每次只等待一个精确 seek，快速拖动时直接跳到最新位置。
    func seek(_ seconds: Double) {
        pause()
        position = min(max(start, seconds), max(start, end - 0.001))
        pendingSeek = time(position)
        flushSeek()
    }

    private func flushSeek() {
        guard !seeking, let target = pendingSeek, let item = video.currentItem else { return }
        pendingSeek = nil
        seeking = true
        camera.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        video.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, item === self.video.currentItem else { return }
                self.seeking = false
                if self.pendingSeek != nil { self.flushSeek() }
                else if self.playing { self.play() }
            }
        }
    }

    func toggle() {
        if playing { pause(); return }
        guard end > start else { return }
        if position >= end - 0.002 { seek(start) }
        playing = true
        play()
    }

    private func play() {
        guard !seeking else { return }
        video.playImmediately(atRate: Float(speed))
        if cameraURL != nil { camera.playImmediately(atRate: Float(speed)) }
        if link == nil, let screen = NSScreen.main {
            let display = screen.displayLink(target: self, selector: #selector(updatePosition))
            display.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            display.add(to: .main, forMode: .common)
            link = display
        }
    }

    @objc private func updatePosition() {
        let seconds = video.currentTime().seconds
        guard seconds.isFinite else { return }
        if seconds >= end - 0.001 || (video.rate == 0 && seconds >= end - 0.05) {
            pause()
            position = end
            return
        }
        position = seconds
        if cameraURL != nil && abs(lastCameraCheck - seconds) > 0.5 {
            lastCameraCheck = seconds
            if abs(camera.currentTime().seconds - seconds) > 0.065,
               seconds < (camera.currentItem?.duration.seconds ?? 0) {
                camera.seek(to: time(seconds), toleranceBefore: .zero, toleranceAfter: time(0.02))
                camera.playImmediately(atRate: Float(speed))
            }
        }
    }

    func pause() {
        link?.invalidate()
        link = nil
        video.pause()
        camera.pause()
        if playing { playing = false }
    }
}

struct CameraPlan {
    var frames: [CameraFrameC] = []
    var automatic: [Range<Double>] = []
    var start = 0.0
    var speed = 1.0

    func frame(at seconds: Double) -> CameraFrameC {
        guard !frames.isEmpty else {
            var idle = CameraFrameC()
            idle.scale = 1
            idle.click_age_ms = -1
            return idle
        }
        let index = Int(max(0, seconds - start) / speed * 60 + 0.00001)
        return frames[min(index, frames.count - 1)]
    }

    static func build(project: StudioProject, duration: Double, trace: [TraceSample]) throws -> CameraPlan {
        var settings = project
        settings.fps = 60
        let end = settings.effectiveEnd(duration: duration)
        let count = Int(ceil((end - settings.start) * 60 / settings.speed - 1e-6))
        guard count > 0, !trace.isEmpty || !settings.manual.isEmpty else { return CameraPlan() }
        let frames = try CameraTrack.plan(project: settings, trace: trace, end: end, count: count)
        var ranges: [Range<Double>] = []
        var beginning: Double?
        for (index, frame) in frames.enumerated() {
            let time = settings.start + Double(index) * settings.speed / 60
            if frame.scale > 1.005 && settings.manualFocus(at: time) == nil {
                if beginning == nil { beginning = time }
            } else if let lower = beginning {
                ranges.append(lower..<time)
                beginning = nil
            }
        }
        if let lower = beginning, lower < end { ranges.append(lower..<end) }
        return CameraPlan(frames: frames, automatic: ranges, start: settings.start, speed: settings.speed)
    }
}

enum Filmstrip {
    static let cache = NSCache<NSString, NSArray>()

    static func images(_ url: URL, duration: Double, count: Int) async -> [CGImage] {
        let key = "\(url.path)-\(duration)-\(count)" as NSString
        if let cached = cache.object(forKey: key) as? [CGImage] { return cached }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 200, height: 128)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        var result: [CGImage] = []
        for index in 0..<count {
            guard !Task.isCancelled else { return [] }
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            if let frame = try? await generator.image(at: time) { result.append(frame.image) }
        }
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.setObject(result as NSArray, forKey: key, cost: result.reduce(0) { $0 + $1.bytesPerRow * $1.height })
        return result
    }
}
