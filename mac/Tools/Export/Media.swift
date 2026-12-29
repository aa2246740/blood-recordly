import QuartzCore
import AVFoundation
import CoreVideo

struct ExportError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func now() -> Double { CACurrentMediaTime() }

func videoAttributes(width: Int, height: Int) -> [String: Any] {
    [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
     kCVPixelBufferWidthKey as String: width,
     kCVPixelBufferHeightKey as String: height,
     kCVPixelBufferMetalCompatibilityKey as String: true,
     kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
}

struct Movie {
    let asset: AVURLAsset
    let video: AVAssetTrack
    let duration: Double
    let width: Int
    let height: Int

    init(url: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExportError("找不到视频轨道，文件为 \(url.lastPathComponent)")
        }
        let size = try await video.load(.naturalSize)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, size.width > 0, size.height > 0 else {
            throw ExportError("视频尺寸或时长无效")
        }
        self.asset = asset
        self.video = video
        self.duration = duration
        width = Int(size.width)
        height = Int(size.height)
    }
}

struct Timeline {
    let project: StudioProject
    let end: Double
    let count: Int
    let width: Int
    let height: Int
    let first: Int
    let last: Int

    init(project: StudioProject, movie: Movie, preview: Double?) throws {
        let stop = project.effectiveEnd(duration: movie.duration)
        let duration = (stop - project.start) / project.speed
        guard duration > 0, duration <= StudioProject.maxSeconds else {
            throw ExportError("剪辑起点超出视频范围，或输出超过 24 小时。")
        }
        self.project = project
        end = stop
        count = max(1, Int(ceil(duration * Double(project.fps) - 1e-6)))
        if let preview {
            guard preview.isFinite, preview >= project.start, preview <= stop + 0.001 else {
                throw ExportError("预览时间超出剪辑范围")
            }
            let index = (preview - project.start) / project.speed * Double(project.fps)
            first = min(count - 1, Int(floor(index + 1e-9)))
            last = first
        } else {
            first = 0
            last = count - 1
        }
        width = project.width == 0 ? movie.width & ~1 : project.width
        height = project.width == 0 ? movie.height & ~1 :
            2 * Int((Double(width * movie.height) / Double(2 * movie.width)).rounded(.toNearestOrEven))
        guard (16...8192).contains(width), (16...8192).contains(height) else {
            throw ExportError("视频宽高需在 16 到 8192 像素之间")
        }
    }

    func partitions(count: Int) -> [Range<Int>] {
        let length = last - first + 1
        return (0..<count).map { index in
            let start = first + length * index / count
            let end = first + length * (index + 1) / count
            return start..<end
        }
    }

    func sourceTime(_ index: Int) -> Double {
        project.start + Double(index) * project.speed / Double(project.fps)
    }
}

/// Single-owner, presentation-ordered reader. Keep one frame of lookahead so
/// nonintegral cuts, slow motion and variable frame rates use media timestamps.
final class VideoReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var current: CVPixelBuffer?
    private var next: CMSampleBuffer?
    private var finished = false

    init(movie: Movie, start: Double) throws {
        reader = try AVAssetReader(asset: movie.asset)
        output = AVAssetReaderTrackOutput(track: movie.video, outputSettings:
            videoAttributes(width: movie.width, height: movie.height))
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ExportError("无法解码视频轨道") }
        reader.add(output)
        // A short preroll preserves the preceding frame when a cut is between PTSs.
        let offset = max(0, min(movie.duration, start) - 0.5)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: offset, preferredTimescale: 60000),
                                       duration: .positiveInfinity)
        guard reader.startReading() else { throw reader.error ?? ExportError("无法启动视频解码") }
    }

    func image(at time: Double) throws -> CVPixelBuffer {
        while !finished {
            if next == nil { next = output.copyNextSampleBuffer() }
            guard let sample = next else {
                if reader.status == .failed { throw reader.error ?? ExportError("视频解码中断") }
                finished = true
                break
            }
            if current != nil && sample.presentationTimeStamp.seconds > time + 1e-7 { break }
            guard let buffer = sample.imageBuffer else { throw ExportError("解码帧缺少图像") }
            current = buffer
            next = nil
        }
        guard let current else { throw ExportError("没有可用的视频帧") }
        return current
    }

    deinit { reader.cancelReading() }
}

final class OutputPool {
    private let pool: CVPixelBufferPool
    private static let colors: CFDictionary = [
        kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
        kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
        kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2
    ] as CFDictionary

    init(timeline: Timeline) throws {
        let attributes = videoAttributes(width: timeline.width, height: timeline.height)
        var result: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &result) == 0,
              let result else { throw ExportError("无法创建视频缓冲池") }
        pool = result
    }

    func allocate() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == 0, let buffer else {
            throw ExportError("无法分配视频帧")
        }
        CVBufferSetAttachments(buffer, Self.colors, .shouldPropagate)
        return buffer
    }
}
