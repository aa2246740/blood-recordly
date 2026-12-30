import AppKit
import AVFoundation
import ScreenCaptureKit

/// ScreenCaptureKit 录制器：SCStream + SCRecordingOutput 直接写 MP4（含系统声音与可选麦克风），
/// 同时用一个轻量输出记录首帧时间，作为鼠标轨迹的 0 点。
@MainActor
final class ScreenRecorder: NSObject, ObservableObject {
    @Published private(set) var phase: RecordingPhase = .idle
    @Published private(set) var startedAt: Date?
    @Published private(set) var lastResult: RecordingResult?

    var isActive: Bool { phase.isActive }
    var isRecording: Bool { phase == .recording }

    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var tap: FrameTap?
    private var telemetry: PointerTelemetry?
    private var request: RecordingRequest?
    private var folder: URL?
    private var videoURL: URL?
    private var countdownTask: Task<Void, Never>?
    private var finishContinuation: CheckedContinuation<Error?, Never>?
    private var finishError: Error?
    private var recordingDidFinish = false
    private var recordingStartHost: Double?
    private let sampleQueue = DispatchQueue(label: "shuangjing.capture.samples", qos: .userInitiated)

    /// 开始录制。countdown 为倒计时秒数（0 表示立即开始）。
    func start(_ req: RecordingRequest, countdown: Int, onFinished: @escaping (Result<RecordingResult, Error>) -> Void) {
        guard !isActive else { return }
        request = req
        phase = .preparing
        countdownTask = Task { [weak self] in
            guard let self else { return }
            do {
                if req.microphone {
                    let granted = await AVCaptureDevice.requestAccess(for: .audio)
                    if !granted {
                        throw StudioError(message: L.t(
                            "未获得麦克风权限。请在「系统设置 → 隐私与安全性 → 麦克风」中允许 metal-rec，或关闭麦克风。",
                            "Microphone access denied. Enable metal-rec in System Settings → Privacy & Security → Microphone, or mute the microphone."
                        ))
                    }
                }
                try await self.prepare(req)
                for n in stride(from: countdown, to: 0, by: -1) {
                    self.phase = .countdown(n)
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
                try Task.checkCancellation()
                self.pendingFinish = onFinished
                try await self.begin()
            } catch is CancellationError {
                self.pendingFinish = nil
                self.teardown()
                self.phase = .idle
            } catch {
                self.pendingFinish = nil
                self.teardown()
                self.phase = .failed(error.localizedDescription)
                onFinished(.failure(error))
            }
        }
    }

    private var pendingFinish: ((Result<RecordingResult, Error>) -> Void)?

    /// 倒计时阶段取消。
    func cancelPending() {
        if case .countdown = phase { countdownTask?.cancel() }
        else if phase == .preparing { countdownTask?.cancel() }
    }

    func resetFailure() {
        if case .failed = phase { phase = .idle }
    }

    private func prepare(_ req: RecordingRequest) async throws {
        let ownApp = try await Self.ownApplication()
        let filter: SCContentFilter
        let rect: CGRect
        var windowID: CGWindowID?
        let config = SCStreamConfiguration()

        switch req.target {
        case .display(let d):
            filter = SCContentFilter(display: d.display, excludingApplications: ownApp.map { [$0] } ?? [], exceptingWindows: [])
            rect = d.frame
        case .region(let d, let r):
            filter = SCContentFilter(display: d.display, excludingApplications: ownApp.map { [$0] } ?? [], exceptingWindows: [])
            let local = r.intersection(CGRect(origin: .zero, size: d.frame.size))
            guard local.width >= 16, local.height >= 16 else {
                throw StudioError(message: L.t("选定区域太小，请重新框选。", "Selected area is too small. Please drag a larger region."))
            }
            config.sourceRect = local
            rect = local.offsetBy(dx: d.frame.minX, dy: d.frame.minY)
        case .window(let w):
            filter = SCContentFilter(desktopIndependentWindow: w.window)
            rect = w.frame
            windowID = w.id
        }

        let scale = CGFloat(max(1, filter.pointPixelScale))
        let (pw, ph) = CaptureGeometry.pixelSize(points: rect.size, scale: scale, maxLongSide: req.maxLongSide)
        config.width = pw
        config.height = ph
        // 60 Hz 显示回调会有细微抖动，采集间隔留出余量；高刷屏（如 120 Hz ProMotion）用 75 Hz 上限，避免实际录成 120 帧。
        let screenRefresh = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        let captureRate: Int
        if req.fps >= 60 {
            captureRate = screenRefresh > 65 ? max(req.fps, 75) : max(120, req.fps * 2)
        } else {
            captureRate = max(1, req.fps)
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(captureRate))
        config.showsCursor = req.showSystemCursor
        config.queueDepth = 6
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.sRGB
        config.scalesToFit = true
        config.capturesAudio = req.systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.captureMicrophone = req.microphone
        if req.microphone, let id = req.microphoneID { config.microphoneCaptureDeviceID = id }

        let folder = try AppFiles.makeUniqueFolder(in: req.outputFolder, name: AppFiles.timestampName(prefix: "屏幕录制"))
        let videoURL = folder.appendingPathComponent("recording.mp4")
        self.folder = folder
        self.videoURL = videoURL

        let out = SCRecordingOutputConfiguration()
        out.outputURL = videoURL
        out.outputFileType = .mp4
        out.videoCodecType = .h264
        let recOut = SCRecordingOutput(configuration: out, delegate: self)

        let tap = FrameTap()
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(tap, type: .screen, sampleHandlerQueue: sampleQueue)
        if req.systemAudio { try stream.addStreamOutput(tap, type: .audio, sampleHandlerQueue: sampleQueue) }
        if req.microphone { try stream.addStreamOutput(tap, type: .microphone, sampleHandlerQueue: sampleQueue) }
        try stream.addRecordingOutput(recOut)

        self.stream = stream
        self.recordingOutput = recOut
        self.tap = tap
        self.telemetry = PointerTelemetry(rect: rect, windowID: windowID)
        self.recordingDidFinish = false
        self.finishError = nil
        self.recordingStartHost = nil
    }

    private func begin() async throws {
        guard let stream else { throw StudioError(message: L.t("录制尚未准备好。", "Recorder is not ready yet.")) }
        telemetry?.start()
        do {
            try await stream.startCapture()
        } catch {
            telemetry?.stop()
            throw StudioError(message: L.t("无法开始录制：\(error.localizedDescription)", "Could not start recording: \(error.localizedDescription)"))
        }
        startedAt = Date()
        phase = .recording
    }

    /// 停止录制并生成工程。
    func stop() {
        guard phase == .recording, let stream else { return }
        phase = .finishing
        Task { [weak self] in
            guard let self else { return }
            do { try await stream.stopCapture() } catch { /* 流已被系统停止时会报错，继续收尾 */ }
            let err = await self.waitForRecordingFinish()
            await self.finalize(error: err)
        }
    }

    private func waitForRecordingFinish() async -> Error? {
        if recordingDidFinish { return finishError }
        return await withCheckedContinuation { (c: CheckedContinuation<Error?, Never>) in
            self.finishContinuation = c
            // 兜底：8 秒内没有收到完成回调也继续收尾
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                self?.resumeFinish()
            }
        }
    }

    private func resumeFinish() {
        guard let c = finishContinuation else { return }
        finishContinuation = nil
        c.resume(returning: finishError)
    }

    private func finalize(error: Error?) async {
        telemetry?.stop()
        let callback = pendingFinish
        pendingFinish = nil
        defer { teardown() }
        guard let folder, let videoURL, let req = request else {
            phase = .failed("录制状态异常")
            return
        }
        let fm = FileManager.default
        let size = ((try? fm.attributesOfItem(atPath: videoURL.path))?[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else {
            let msg = "录制文件没有写入内容" + (error.map { "：\($0.localizedDescription)" } ?? "。")
            phase = .failed(msg)
            callback?(.failure(StudioError(message: msg)))
            return
        }
        let asset = AVURLAsset(url: videoURL)
        let loaded = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? .nan
        let duration = loaded
        let start = tap?.firstFrameHostTime ?? recordingStartHost ?? 0
        let samples = telemetry?.trace(videoStart: start, duration: duration.isFinite ? duration : nil) ?? []
        var traceURL: URL?
        if !samples.isEmpty {
            let u = folder.appendingPathComponent("trace.csv")
            if (try? TraceCSV.write(samples, to: u)) != nil { traceURL = u }
        }
        var project = StudioProject(inputURL: videoURL)
        project.traceURL = traceURL
        project.fps = min(60, max(1, req.fps))
        project.audio = req.systemAudio || req.microphone
        let projectURL = folder.appendingPathComponent("工程.\(StudioProject.fileExtension)")
        do {
            try project.save(to: projectURL)
        } catch {
            phase = .failed("保存工程失败：\(error.localizedDescription)")
            callback?(.failure(error))
            return
        }
        let result = RecordingResult(folder: folder, videoURL: videoURL, traceURL: traceURL, projectURL: projectURL,
                                     duration: duration.isFinite ? duration : 0,
                                     clickCount: samples.filter(\.click).count)
        lastResult = result
        phase = .idle
        startedAt = nil
        callback?(.success(result))
    }

    private func teardown() {
        telemetry?.stop()
        stream = nil
        recordingOutput = nil
        tap = nil
        telemetry = nil
        countdownTask = nil
        startedAt = nil
        // rmdir 只删除空目录，保留所有已写入素材。
        if let folder { _ = rmdir(folder.path) }
        folder = nil
        videoURL = nil
    }

    static func ownApplication() async throws -> SCRunningApplication? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let pid = ProcessInfo.processInfo.processIdentifier
        return content.applications.first { $0.processID == pid }
    }
}

extension ScreenRecorder: SCStreamDelegate, SCRecordingOutputDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        // 系统菜单栏「停止共享」、窗口关闭、显示器断开等：按正常停止收尾
        Task { @MainActor in
            guard self.phase == .recording else { return }
            self.phase = .finishing
            let err = await self.waitForRecordingFinish()
            await self.finalize(error: err)
        }
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        let now = CACurrentMediaTime()
        Task { @MainActor in if self.recordingStartHost == nil { self.recordingStartHost = now } }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in
            self.finishError = error
            self.recordingDidFinish = true
            self.resumeFinish()
            if self.phase == .recording { self.stop() }
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            self.recordingDidFinish = true
            self.resumeFinish()
        }
    }
}

/// 只记录首个完整帧的呈现时间（宿主时钟），丢弃其余样本。
final class FrameTap: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var first: Double?

    var firstFrameHostTime: Double? { lock.lock(); defer { lock.unlock() }; return first }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        lock.lock(); let have = first != nil; lock.unlock()
        guard !have, sampleBuffer.isValid else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: raw), status != .complete {
            return
        }
        let pts = CMTimeGetSeconds(sampleBuffer.presentationTimeStamp)
        guard pts.isFinite else { return }
        lock.lock(); if first == nil { first = pts }; lock.unlock()
    }
}
