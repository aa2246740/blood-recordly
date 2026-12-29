import AVFoundation
import VideoToolbox

/// First failure wins. A failed stage makes upstream producers stop, while
/// already submitted buffers still drain before the writer is cancelled.
final class PipelineStatus {
    // A cancellation must wake the muxer and any producer stalled behind a
    // later chunk. Both sides use the same condition as the error state.
    fileprivate let changed = NSCondition()
    fileprivate private(set) var failure: Error?

    func fail(_ error: Error) {
        changed.withLock {
            guard failure == nil else { return }
            failure = error
            changed.broadcast()
        }
    }

    var error: Error? { changed.withLock { failure } }

    func check() throws {
        if let error { throw error }
    }
}

final class AudioTrack {
    let input: AVAssetWriterInput
    let reader: AVAssetReader
    private let output: AVAssetReaderAudioMixOutput
    private let duration: CMTime

    init(tracks: [AVAssetTrack], timeline: Timeline) throws {
        let composition = AVMutableComposition()
        let start = CMTime(seconds: timeline.project.start, preferredTimescale: 48000)
        let end = CMTime(seconds: timeline.end, preferredTimescale: 48000)
        var mixed: [AVMutableCompositionTrack] = []
        for track in tracks {
            guard let destination = composition.addMutableTrack(withMediaType: .audio,
                        preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw ExportError("无法添加混音轨道")
            }
            try destination.insertTimeRange(CMTimeRange(start: start, end: end), of: track, at: .zero)
            mixed.append(destination)
        }
        duration = CMTimeMultiplyByFloat64(end - start, multiplier: 1 / timeline.project.speed)
        composition.scaleTimeRange(CMTimeRange(start: .zero, duration: end - start), toDuration: duration)
        reader = try AVAssetReader(asset: composition)
        output = AVAssetReaderAudioMixOutput(audioTracks: mixed, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.audioTimePitchAlgorithm = .timeDomain
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ExportError("音轨无法混音") }
        reader.add(output)
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160000
        ])
        input.expectsMediaDataInRealTime = false
    }

    deinit { reader.cancelReading() }

    func nextSample() throws -> CMSampleBuffer? {
        guard let sample = output.copyNextSampleBuffer() else {
            if let error = reader.error { throw error }
            return nil
        }
        // The time-stretch filter can emit a variable tail past the final edit,
        // even with a reader timeRange. Trim only the last interleaved PCM buffer.
        let remaining = duration - sample.presentationTimeStamp
        let frames = CMTimeConvertScale(remaining, timescale: 48000, method: .roundHalfAwayFromZero).value
        guard frames > 0 else { return nil }
        guard frames < sample.numSamples else { return sample }
        var trimmed: CMSampleBuffer?
        let result = CMSampleBufferCopySampleBufferForRange(allocator: nil, sampleBuffer: sample,
            sampleRange: CFRange(location: 0, length: Int(frames)), sampleBufferOut: &trimmed)
        guard result == noErr, let trimmed else { throw ExportError("裁剪变速音轨失败") }
        return trimmed
    }
}

private func checkVT(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw ExportError("\(operation)失败（VideoToolbox \(status)）") }
}

private func makeSession(_ timeline: Timeline) throws -> VTCompressionSession {
    let spec = [
        kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
        kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true
    ] as CFDictionary
    let width = timeline.width
    let height = timeline.height
    let fps = timeline.project.fps
    var session: VTCompressionSession?
    try checkVT(VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
        codecType: kCMVideoCodecType_H264, encoderSpecification: spec,
        imageBufferAttributes: videoAttributes(width: width, height: height) as CFDictionary,
        compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
        compressionSessionOut: &session), "启动 H.264 硬件编码")
    guard let session else { throw ExportError("没有可用的 H.264 硬件编码器") }
    do {
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: false,
            kVTCompressionPropertyKey_Quality: 0.82,
            kVTCompressionPropertyKey_SuggestedLookAheadFrameCount: 0,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: fps,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: fps * 2,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ]
        try checkVT(VTSessionSetProperties(session, propertyDictionary: settings as CFDictionary), "设置编码参数")
        // Some hardware encoders do not expose the optional energy preference.
        let efficiency = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaximizePowerEfficiency,
                                              value: kCFBooleanFalse)
        if efficiency != kVTPropertyNotSupportedErr { try checkVT(efficiency, "设置编码性能偏好") }
        try checkVT(VTCompressionSessionPrepareToEncodeFrames(session), "预热编码器")
        return session
    } catch {
        VTCompressionSessionInvalidate(session)
        throw error
    }
}

protocol VideoEncoder: AnyObject {
    var format: CMVideoFormatDescription { get }
    func encode(_ image: CVPixelBuffer, index: Int, to writer: MovieWriter) throws
    func drain(to writer: MovieWriter) throws
}

final class VTEncoder: VideoEncoder {
    let format: CMVideoFormatDescription
    private let session: VTCompressionSession
    private let fps: Int32

    init(timeline: Timeline) throws {
        fps = Int32(timeline.project.fps)
        var hint: CMVideoFormatDescription?
        try checkVT(CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264,
            width: Int32(timeline.width), height: Int32(timeline.height), extensions: nil,
            formatDescriptionOut: &hint), "创建 H.264 格式")
        guard let hint else { throw ExportError("无法创建 H.264 格式") }
        format = hint
        session = try makeSession(timeline)
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func encode(_ image: CVPixelBuffer, index: Int, to writer: MovieWriter) throws {
        try writer.reserveFrame(index: index)
        let code = VTCompressionSessionEncodeFrame(session, imageBuffer: image,
            presentationTimeStamp: CMTime(value: Int64(index), timescale: fps),
            duration: CMTime(value: 1, timescale: fps), frameProperties: nil,
            infoFlagsOut: nil) { code, flags, sample in
                guard code == noErr, !flags.contains(.frameDropped), let sample else {
                    writer.status.fail(ExportError("第 \(index + 1) 帧编码失败（\(code)）"))
                    return
                }
                writer.accept(sample, index: index)
            }
        try checkVT(code, "编码视频帧")
    }

    func drain(to writer: MovieWriter) throws {
        try checkVT(VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid), "完成编码")
    }
}

/// Only the mux queue appends video. Completed packets from any chunk can
/// arrive early, but are consumed strictly in ascending global frame order.
final class MovieWriter {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AudioTrack?
    private let timeline: Timeline
    let status: PipelineStatus
    private let mux = DispatchQueue(label: "shuangjing.video.mux", qos: .userInitiated)
    private let finished = DispatchGroup()
    private var arrivals: NSCondition { status.changed }
    // Count submitted frames until the writer consumes their encoded samples.
    // A cancelled session may discard samples while the writer is shutting down.
    private let capacity: Int
    private let inFlightWindow = 32
    private var pending = 0
    private var sealed = false
    private var waiting: [Int: CMSampleBuffer] = [:]
    private var next = 0
    private var videoEnded = false
    private var audioEnded = false
    private(set) var appendSeconds = 0.0

    init(destination: URL, timeline: Timeline, audio: AudioTrack?, status: PipelineStatus,
         format: CMVideoFormatDescription, parallel: Bool, fastStart: Bool) throws {
        // Allow later chunks to buffer compressed packets, never raw video.
        // The current chunk can always make progress even when this fills.
        capacity = parallel ? 4096 : inFlightWindow
        self.timeline = timeline
        self.audio = audio
        self.status = status
        writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        // Fast-start rewrites the whole file at finish. Preserve the original
        // VideoToolbox path and avoid that second write for multicore exports.
        writer.shouldOptimizeForNetworkUse = fastStart
        video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        video.expectsMediaDataInRealTime = false
        guard writer.canAdd(video) else { throw ExportError("无法写入 H.264 视频轨道") }
        writer.add(video)
        if let audio {
            guard writer.canAdd(audio.input) else { throw ExportError("无法写入 AAC 音轨") }
            writer.add(audio.input)
            guard audio.reader.startReading() else {
                throw audio.reader.error ?? ExportError("音轨读取失败")
            }
        }
        guard writer.startWriting() else {
            throw writer.error ?? ExportError("无法创建 MP4")
        }
        writer.startSession(atSourceTime: .zero)
        finished.enter()
        video.requestMediaDataWhenReady(on: mux) { [weak self] in self?.pumpVideo() }
        if let audio {
            finished.enter()
            let audioQueue = DispatchQueue(label: "shuangjing.audio.mux", qos: .userInitiated)
            audio.input.requestMediaDataWhenReady(on: audioQueue) { [weak self] in self?.pumpAudio() }
        }
    }

    private func pumpAudio() {
        guard let audio, !audioEnded else { return }
        while audio.input.isReadyForMoreMediaData {
            let appended = autoreleasepool { () -> Bool in
                do {
                    guard status.error == nil, let sample = try audio.nextSample() else { return false }
                    if audio.input.append(sample) { return true }
                    status.fail(writer.error ?? ExportError("音频写入失败"))
                } catch {
                    status.fail(error)
                }
                return false
            }
            if !appended {
                audioEnded = true
                audio.input.markAsFinished()
                finished.leave()
                break
            }
        }
    }

    private func pumpVideo() {
        guard !videoEnded else { return }
        while next < timeline.count && video.isReadyForMoreMediaData {
            // requestMediaDataWhenReady keeps invoking a block that returns
            // while ready. Sleep on an actual arrival instead of spinning.
            arrivals.lock()
            while waiting[next] == nil && !sealed && status.failure == nil {
                arrivals.wait()
            }
            let aborted = status.failure != nil
            let sample: CMSampleBuffer?
            if aborted {
                sample = nil
                waiting.removeAll()
                pending = 0
                arrivals.broadcast()
            } else {
                sample = waiting.removeValue(forKey: next)
                if sample != nil {
                    pending -= 1
                    next += 1
                    if pending >= capacity - 1 { arrivals.broadcast() }
                }
            }
            arrivals.unlock()
            guard let sample else {
                if !aborted { status.fail(ExportError("缺少第 \(next + 1) 帧")) }
                videoEnded = true
                video.markAsFinished()
                finished.leave()
                return
            }
            let start = now()
            let success = video.append(sample)
            appendSeconds += now() - start
            guard success else {
                status.fail(writer.error ?? ExportError("视频写入失败"))
                arrivals.lock()
                waiting.removeAll()
                pending = 0
                arrivals.broadcast()
                arrivals.unlock()
                videoEnded = true
                video.markAsFinished()
                finished.leave()
                return
            }
        }
        if next == timeline.count {
            videoEnded = true
            video.markAsFinished()
            finished.leave()
        }
    }

    func reserveFrame(index: Int) throws {
        arrivals.lock()
        defer { arrivals.unlock() }
        while pending >= capacity && index >= next + inFlightWindow {
            if let error = status.failure { throw error }
            guard arrivals.wait(until: Date(timeIntervalSinceNow: 30)) else {
                throw writer.error ?? ExportError("等待写入视频超时")
            }
        }
        if let error = status.failure { throw error }
        pending += 1
    }

    func accept(_ sample: CMSampleBuffer, index: Int) {
        arrivals.lock()
        waiting[index] = sample
        if index == next { arrivals.broadcast() }
        arrivals.unlock()
    }

    func finish() throws {
        arrivals.lock()
        sealed = true
        arrivals.broadcast()
        arrivals.unlock()
        do {
            try status.check()
            guard finished.wait(timeout: .now() + 30) == .success else {
                throw writer.error ?? ExportError("等待音视频封装超时")
            }
            try status.check()
            let done = DispatchSemaphore(value: 0)
            writer.finishWriting { done.signal() }
            done.wait()
            guard writer.status == .completed else { throw writer.error ?? ExportError("MP4 封装失败") }
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }
}
