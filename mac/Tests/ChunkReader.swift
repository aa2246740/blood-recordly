import AVFoundation

/// Compare visible bytes only. A decoder is free to use different row strides
/// or uninitialized alignment padding when reading a range independently.
private func compare(_ linear: CVPixelBuffer, _ split: CVPixelBuffer, index: Int) throws {
    guard CVPixelBufferLockBaseAddress(linear, .readOnly) == kCVReturnSuccess else {
        throw ExportError("不能读取连续解码帧")
    }
    defer { CVPixelBufferUnlockBaseAddress(linear, .readOnly) }
    guard CVPixelBufferLockBaseAddress(split, .readOnly) == kCVReturnSuccess else {
        throw ExportError("不能读取分段解码帧")
    }
    defer { CVPixelBufferUnlockBaseAddress(split, .readOnly) }
    guard CVPixelBufferGetWidth(linear) == CVPixelBufferGetWidth(split),
          CVPixelBufferGetHeight(linear) == CVPixelBufferGetHeight(split),
          CVPixelBufferGetPlaneCount(linear) == 2, CVPixelBufferGetPlaneCount(split) == 2 else {
        throw ExportError("NV12 画面尺寸或平面数量不一致")
    }
    // Both NV12 planes have a visible row length equal to the luma width.
    let bytes = CVPixelBufferGetWidth(linear)
    for plane in 0..<2 {
        guard let original = CVPixelBufferGetBaseAddressOfPlane(linear, plane),
              let actual = CVPixelBufferGetBaseAddressOfPlane(split, plane) else {
            throw ExportError("NV12 平面缺失")
        }
        let originalStride = CVPixelBufferGetBytesPerRowOfPlane(linear, plane)
        let actualStride = CVPixelBufferGetBytesPerRowOfPlane(split, plane)
        for y in 0..<CVPixelBufferGetHeightOfPlane(linear, plane) {
            if memcmp(original + y * originalStride, actual + y * actualStride, bytes) != 0 {
                throw ExportError("第 \(index + 1) 帧分段解码不一致，平面 \(plane)，第 \(y + 1) 行")
            }
        }
    }
}

@main
struct ChunkReaderTest {
    static func main() async throws {
        let project = try StudioProject.load(from: URL(fileURLWithPath: CommandLine.arguments[1]))
        let movie = try await Movie(url: project.inputURL)
        let timeline = try Timeline(project: project, movie: movie, preview: nil)
        for count in 2...4 {
            let linear = try VideoReader(movie: movie, start: project.start)
            var checked = 0
            for range in timeline.partitions(count: count) {
                let split = try VideoReader(movie: movie, start: timeline.sourceTime(range.lowerBound))
                for index in range {
                    try autoreleasepool {
                        let time = timeline.sourceTime(index)
                        try compare(linear.image(at: time), split.image(at: time), index: index)
                    }
                    checked += 1
                }
            }
            guard checked == timeline.count else { throw ExportError("分段解码帧数不完整") }
            print("\(count) 段，\(checked) 帧的亮度和色度平面全部一致")
        }
    }
}
