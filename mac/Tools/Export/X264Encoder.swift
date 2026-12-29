#if DUOJING_HAS_X264
import AVFoundation

/// One instance per closed GOP partition, accessed by one delivery queue.
/// Only the compressed access unit is copied. The raw NV12 planes are borrowed.
final class X264Encoder: VideoEncoder {
    let format: CMVideoFormatDescription
    private let handle: OpaquePointer
    private let fps: Int32

    init(timeline: Timeline, threads: Int, balanced: Bool = false) throws {
        fps = Int32(timeline.project.fps)
        var headers = DJParameterSets()
        guard let handle = DJOpenEncoder(Int32(timeline.width), Int32(timeline.height),
                                         fps, Int32(threads), balanced, &headers) else {
            throw ExportError("无法启动 x264 多核编码")
        }
        self.handle = handle
        do {
            format = try Self.makeFormat(headers)
        } catch {
            DJCloseEncoder(handle)
            throw error
        }
    }

    deinit { DJCloseEncoder(handle) }

    private static func makeFormat(_ headers: DJParameterSets) throws -> CMVideoFormatDescription {
        guard let sequence = headers.sps, let picture = headers.pps else {
            throw ExportError("缺少 H.264 参数集")
        }
        let units = [sequence, picture]
        let sizes = [headers.spsSize, headers.ppsSize]
        var parsed: CMVideoFormatDescription?
        let result = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: nil, parameterSetCount: units.count, parameterSetPointers: units,
            parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &parsed)
        guard result == noErr, let parsed else { throw ExportError("读取 H.264 参数集失败") }

        // Retain the avcC atom parsed from the SPS/PPS. Tag both the track
        // and the bitstream explicitly as limited-range BT.709.
        let dimensions = CMVideoFormatDescriptionGetDimensions(parsed)
        var extensions = CMFormatDescriptionGetExtensions(parsed) as? [String: Any] ?? [:]
        extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCVImageBufferColorPrimaries_ITU_R_709_2
        extensions[kCMFormatDescriptionExtension_TransferFunction as String] = kCVImageBufferTransferFunction_ITU_R_709_2
        extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        extensions[kCMFormatDescriptionExtension_FullRangeVideo as String] = false
        var format: CMVideoFormatDescription?
        let code = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264,
            width: dimensions.width, height: dimensions.height, extensions: extensions as CFDictionary,
            formatDescriptionOut: &format)
        guard code == noErr, let format else { throw ExportError("无法创建 x264 视频格式") }
        return format
    }

    func encode(_ image: CVPixelBuffer, index: Int, to writer: MovieWriter) throws {
        try submit(image, index: index, to: writer)
    }

    func drain(to writer: MovieWriter) throws {
        while DJHasDelayedFrames(handle) {
            try writer.status.check()
            try submit(nil, index: nil, to: writer)
        }
    }

    private func submit(_ image: CVPixelBuffer?, index: Int?, to writer: MovieWriter) throws {
        var packet = DJPacket()
        guard DJEncode(handle, image, Int64(index ?? 0), &packet) else {
            if let index {
                throw ExportError("x264 编码失败，帧号 \(index + 1)")
            }
            throw ExportError("x264 排空编码失败")
        }
        guard packet.size > 0, let bytes = packet.bytes else { return }
        let outputIndex = Int(packet.index)
        try writer.reserveFrame(index: outputIndex)
        var buffer: CMBlockBuffer?
        let created = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
            blockLength: packet.size, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: packet.size, flags: 0, blockBufferOut: &buffer)
        guard created == noErr, let buffer,
              CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: buffer, offsetIntoDestination: 0,
                                            dataLength: packet.size) == noErr else {
            throw ExportError("无法保存 H.264 数据")
        }
        let timestamp = CMTime(value: packet.index, timescale: fps)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: fps),
                                        presentationTimeStamp: timestamp, decodeTimeStamp: timestamp)
        var sample: CMSampleBuffer?
        var length = packet.size
        let result = CMSampleBufferCreateReady(allocator: nil, dataBuffer: buffer, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &length, sampleBufferOut: &sample)
        guard result == noErr, let sample else { throw ExportError("无法生成 H.264 视频帧") }
        DJMarkSync(sample, packet.keyframe)
        writer.accept(sample, index: outputIndex)
    }
}
#endif
