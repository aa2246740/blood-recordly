import AVFoundation
import CoreImage
import Foundation

func logLine(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

private enum EncoderMode: String {
    case auto, x264, balanced, vt

    var isBalanced: Bool { self == .balanced }

    func useMulticore() throws -> Bool {
        #if DUOJING_HAS_X264
        return self != .vt
        #else
        if self == .x264 || self == .balanced {
            throw ExportError("当前版本未包含 x264，请使用 auto 或 vt")
        }
        return false
        #endif
    }
}

private struct Options {
    let input: URL
    let output: URL
    var camera: CameraMode?
    var encoder: EncoderMode = .auto
    var preview: Double?
    var cutout: Int32?
    var dump: URL?

    init(_ args: [String]) throws {
        guard args.count >= 3, ["export", "preview"].contains(args[0]) else {
            throw ExportError("用法为 duojing-export export 工程.json 输出.mp4，或 preview 工程.json 输出.png --time 秒数")
        }
        input = URL(fileURLWithPath: args[1])
        output = URL(fileURLWithPath: args[2])
        let devices: [String: Int32] = ["auto": 0, "ane": 1, "cpu": 2, "gpu": 3]
        var remaining = args.dropFirst(3)
        while let name = remaining.popFirst() {
            guard let value = remaining.popFirst() else { throw ExportError("\(name) 缺少参数") }
            switch name {
            case "--encoder":
                guard let mode = EncoderMode(rawValue: value) else {
                    throw ExportError("编码器只能选 auto、x264、balanced 或 vt")
                }
                encoder = mode
            case "--camera":
                guard let mode = CameraMode(rawValue: value) else { throw ExportError("运镜模式无效") }
                camera = mode
            case "--cutout":
                guard let device = devices[value] else { throw ExportError("抠像设备无效") }
                cutout = device
            case "--time":
                guard let seconds = Double(value), seconds.isFinite else { throw ExportError("预览时间无效") }
                preview = seconds
            case "--dump-camera":
                dump = URL(fileURLWithPath: value)
            default: throw ExportError("未知参数 \(name)")
            }
        }
        let isPreview = args[0] == "preview"
        guard isPreview == (preview != nil) else { throw ExportError("仅预览时需要指定 --time 秒数") }
        guard output.pathExtension.lowercased() == (isPreview ? "png" : "mp4") else {
            throw ExportError("导出请使用 .mp4，预览请使用 .png")
        }
    }
}

private func dumpTrack(_ frames: [CameraFrameC], timeline: Timeline, url: URL) throws {
    let values: [[String: Any]] = frames.enumerated().map { index, frame in
        ["time_ms": Double(index) * 1000 / Double(timeline.project.fps),
         "scale": frame.scale, "focus_x": frame.focus_x, "focus_y": frame.focus_y,
         "cursor_x": frame.cursor_x, "cursor_y": frame.cursor_y,
         "cursor_scale": frame.cursor_scale, "cursor_visible": frame.cursor_visible,
         "click_x": frame.click_x, "click_y": frame.click_y, "click_age_ms": frame.click_age_ms]
    }
    try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]).write(to: url, options: .atomic)
}

private func writePreview(_ pixel: CVPixelBuffer, to url: URL) throws {
    let image = CIImage(cvPixelBuffer: pixel)
    guard let profile = CGColorSpace(name: CGColorSpace.sRGB) else { throw ExportError("无法创建预览色彩空间") }
    try CIContext().writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: profile)
}

/// Only the serial decode queue touches readers. The submission queue owns
/// Vision, caption caches and Metal encoding. The delivery queue owns the
/// reorder buffer and the encoder for one contiguous range of global indices.
private final class Pipeline {
    private let decode = DispatchQueue(label: "shuangjing.decode", qos: .userInitiated)
    private let submit = DispatchQueue(label: "shuangjing.metal", qos: .userInitiated)
    private let deliver = DispatchQueue(label: "shuangjing.encode", qos: .userInitiated)
    // Seven queued frames and the one currently being decoded.
    private let decoded = DispatchSemaphore(value: 7)
    private let active = DispatchSemaphore(value: 8)
    private let group = DispatchGroup()
    private let status: PipelineStatus
    private let timeline: Timeline
    private let frames: [CameraFrameC]
    private let compositor: Compositor
    private let encoder: VideoEncoder?
    private let range: Range<Int>
    private let done = DispatchGroup()
    private var encodeTime = 0.0
    private var drainTime = 0.0
    private let destination: URL
    private var ready: [Int: CVPixelBuffer] = [:]
    private var next: Int
    private var decodeTime = 0.0
    private var gpuTime = 0.0
    private var submitTime = 0.0

    init(timeline: Timeline, frames: [CameraFrameC], range: Range<Int>, compositor: Compositor,
         encoder: VideoEncoder?, destination: URL, status: PipelineStatus) {
        self.range = range
        self.timeline = timeline
        self.frames = frames
        self.compositor = compositor
        self.encoder = encoder
        self.destination = destination
        self.status = status
        next = range.lowerBound
    }

    private func complete(_ result: Result<CVPixelBuffer, Error>, index: Int, seconds: Double,
                          writer: MovieWriter?) {
        deliver.async { [self] in
            defer {
                active.signal()
                group.leave()
            }
            gpuTime += seconds
            do {
                try status.check()
                ready[index] = try result.get()
                while let image = ready.removeValue(forKey: next) {
                    if let encoder, let writer {
                        let begin = now()
                        try encoder.encode(image, index: next, to: writer)
                        encodeTime += now() - begin
                    } else {
                        try writePreview(image, to: destination)
                    }
                    next += 1
                    if encoder != nil && (next % 30 == 0 || next == range.upperBound) {
                        logLine("渲染分段 \(range.lowerBound) \(next - range.lowerBound)/\(timeline.count)")
                    }
                }
            } catch { status.fail(error) }
        }
    }

    private func schedule(_ source: CVPixelBuffer, webcam: CVPixelBuffer?, index: Int, writer: MovieWriter?) {
        group.enter()
        submit.async { [self] in
            active.wait()
            decoded.signal()
            let start = now()
            defer { submitTime += now() - start }
            do {
                try status.check()
                try compositor.submit(index: index, frame: frames[index], source: source,
                                      webcam: webcam) { [self] result, duration in
                    complete(result, index: index, seconds: duration, writer: writer)
                }
            } catch {
                complete(.failure(error), index: index, seconds: 0, writer: writer)
            }
        }
    }

    func start(source: VideoReader, webcam: VideoReader?, writer: MovieWriter?) {
        done.enter()
        group.enter()
        decode.async { [self] in
            defer { group.leave() }
            do {
                for index in range {
                    try status.check()
                    try autoreleasepool {
                        let begin = now()
                        let time = timeline.sourceTime(index)
                        let image = try source.image(at: time)
                        let corner = try webcam?.image(at: time)
                        decodeTime += now() - begin
                        // After taking a slot we must always hand it to submit,
                        // including when a cancellation arrives mid-decode.
                        decoded.wait()
                        schedule(image, webcam: corner, index: index, writer: writer)
                    }
                }
            } catch { status.fail(error) }
        }
        group.notify(queue: deliver) { [self] in
            defer { done.leave() }
            do {
                try status.check()
                guard next == range.upperBound else { throw ExportError("视频帧不完整") }
                if let encoder, let writer {
                    let begin = now()
                    try encoder.drain(to: writer)
                    drainTime = now() - begin
                }
            } catch { status.fail(error) }
        }
    }

    func wait() -> [String: Double] {
        done.wait()
        submit.sync {}
        return ["decode": decodeTime, "submit": submitTime, "gpu": gpuTime,
                "encode": encodeTime, "drain": drainTime]
    }
}

private func makeEncoders(timeline: Timeline, partitions: Int, multicore: Bool, balanced: Bool) throws -> [VideoEncoder] {
    #if DUOJING_HAS_X264
    if multicore {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let threads = partitions > 1 ? max(2, (cores + 4) / partitions) : max(8, cores + 4)
        var encoders: [VideoEncoder] = []
        for _ in 0..<partitions {
            let encoder = try X264Encoder(timeline: timeline, threads: threads, balanced: balanced)
            if let first = encoders.first,
               !CMFormatDescriptionEqual(first.format, otherFormatDescription: encoder.format) {
                throw ExportError("分段的 H.264 参数不一致")
            }
            encoders.append(encoder)
        }
        return encoders
    }
    #endif
    return [try VTEncoder(timeline: timeline)]
}

private func openReaders(movie: Movie, timeline: Timeline, ranges: [Range<Int>]) async throws -> [VideoReader] {
    try await withThrowingTaskGroup(of: (Int, VideoReader).self) { group in
        for range in ranges {
            group.addTask {
                let time = timeline.sourceTime(range.lowerBound)
                return (range.lowerBound, try VideoReader(movie: movie, start: time))
            }
        }
        var readers: [(Int, VideoReader)] = []
        for try await entry in group { readers.append(entry) }
        return readers.sorted { $0.0 < $1.0 }.map { $0.1 }
    }
}

@main
struct Exporter {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            let start = now()
            if args == ["warmup"] {
                _ = try Shader()
                logLine("硬件导出已预热")
                return
            }
            try await run(Options(args), start: start)
        } catch {
            logLine("处理失败，\(error.localizedDescription)")
            exit(1)
        }
    }

    private static func run(_ options: Options, start: Double) async throws {
        var project = try StudioProject.load(from: options.input)
        if let mode = options.camera { project.cameraMode = mode }
        let protected = [options.input, project.inputURL, project.traceURL, project.webcamURL, project.wallpaperURL].compactMap { $0 }
        let output = options.output
        guard !protected.contains(output), options.dump != output,
              !protected.contains(where: { $0 == options.dump }) else {
            throw ExportError("请给输出文件选一个新路径，避免覆盖原素材或工程。")
        }
        if !project.webcamEnabled { project.webcamURL = nil }
        async let shader = Shader()
        let movie = try await Movie(url: project.inputURL)
        let timeline = try Timeline(project: project, movie: movie, preview: options.preview)
        let planStart = now()
        let samples = try project.traceURL.map(TraceCSV.load) ?? []
        let frames = try CameraTrack.plan(project: project, trace: samples, end: timeline.end,
                                          count: options.dump == nil ? timeline.last + 1 : timeline.count)
        let planTime = now() - planStart
        let multicore = try options.preview == nil && options.encoder.useMulticore()
        let parallel = multicore && project.webcamURL == nil && options.cutout == nil && timeline.count >= 360
        // Two readers had the best end-to-end throughput on M1. Each extra
        // seek also decodes the preceding keyframe and preroll.
        let partitions = parallel ? 2 : 1
        let ranges = timeline.partitions(count: partitions)
        async let sources = openReaders(movie: movie, timeline: timeline, ranges: ranges)
        let first = timeline.sourceTime(timeline.first)
        var webcam: VideoReader?
        if let url = project.webcamURL {
            webcam = try await VideoReader(movie: Movie(url: url), start: first)
        }
        var audio: AudioTrack?
        if project.audio && options.preview == nil {
            let tracks = try await movie.asset.loadTracks(withMediaType: .audio)
            if !tracks.isEmpty { audio = try AudioTrack(tracks: tracks, timeline: timeline) }
        }
        let files = FileManager.default
        let directory = output.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        // Fast-start MP4 can leave AVFoundation sidecars next to the movie.
        // Stage them together on the destination volume for a single atomic rename.
        let staging = directory.appendingPathComponent(".duojing-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent("render.\(output.pathExtension)")
        let status = PipelineStatus()
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { status.fail(ExportError("已取消导出")) }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }
        let balanced = multicore && options.encoder.isBalanced
        let encoders = options.preview == nil
            ? try makeEncoders(timeline: timeline, partitions: partitions, multicore: multicore, balanced: balanced)
            : []
        let prepared = now()
        let sharedShader = try await shader
        let pipelines = try ranges.enumerated().map { index, range in
            let compositor = try Compositor(shader: sharedShader, timeline: timeline, cutout: options.cutout)
            return Pipeline(timeline: timeline, frames: frames, range: range, compositor: compositor,
                            encoder: encoders.isEmpty ? nil : encoders[index], destination: temporary, status: status)
        }
        let composed = now()
        let readers = try await sources
        let loaded = now()
        let writer = try encoders.first.map { encoder in
            try MovieWriter(destination: temporary, timeline: timeline, audio: audio, status: status,
                            format: encoder.format, parallel: parallel, fastStart: !multicore || balanced)
        }
        let initialized = now()
        for (pipeline, source) in zip(pipelines, readers) {
            pipeline.start(source: source, webcam: webcam, writer: writer)
        }
        // Per-stage counters sum work across partitions. Pipeline is elapsed wall time.
        var timings: [String: Double] = [:]
        for pipeline in pipelines {
            for (key, duration) in pipeline.wait() { timings[key, default: 0] += duration }
        }
        let finish = now()
        try writer?.finish()
        try status.check()
        timings["append"] = writer?.appendSeconds ?? 0
        timings["pipeline"] = finish - initialized
        timings["finish"] = now() - finish
        if options.preview == nil {
            let label = multicore ? (balanced ? "x264-balanced" : "x264") : "vt"
            logLine("编码器 \(label)，共 \(partitions) 段。")
        }
        if let dump = options.dump { try dumpTrack(frames, timeline: timeline, url: dump) }
        guard rename(temporary.path, output.path) == 0 else { throw ExportError("无法替换输出文件") }
        timings["prepare"] = prepared - start
        timings["metalSetup"] = composed - prepared
        timings["readerWait"] = loaded - composed
        timings["writerSetup"] = initialized - loaded
        timings["init"] = initialized - start
        timings["plan"] = planTime
        timings["total"] = now() - start
        let data = try JSONSerialization.data(withJSONObject: timings, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        logLine("已写入 \(output.lastPathComponent)，共 \(timeline.last - timeline.first + 1) 帧。")
    }
}
