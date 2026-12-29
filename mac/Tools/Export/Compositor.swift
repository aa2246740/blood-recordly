import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import ImageIO
import Metal
import Vision

private typealias Vector = SIMD2<Float>
private typealias Rect = SIMD4<Float>

private func color(_ hex: String) -> Rect {
    let (red, green, blue) = StudioProject.rgb(hex)
    return Rect(Float(red), Float(green), Float(blue), 255) / 255
}

private func uses601(_ image: CVPixelBuffer) -> UInt32 {
    if let matrix = CVBufferCopyAttachment(image, kCVImageBufferYCbCrMatrixKey, nil) as? String {
        return matrix == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String ? 1 : 0
    }
    return CVPixelBufferGetHeight(image) < 720 ? 1 : 0
}

/// Shared with Compose.metal. The texture step is normalized per output pixel.
private struct Composition {
    var size: Vector
    var origin: Vector
    var step: Vector
    var cursor: Vector
    var click: Vector
    var cursorScale: Float
    var ringAge: Float
    var padding: Float
    var inset: Vector
    var shadow: Float
    var radius: Float
    var passthrough: UInt32
    var source601: UInt32
    var webcam601: UInt32 = 0
    var useMask: UInt32 = 0
    var top: Rect
    var bottom: Rect
    var webcam = Rect.zero
    var caption = Rect.zero

    init(_ timeline: Timeline, frame: CameraFrameC, source: CVPixelBuffer) {
        let project = timeline.project
        let dimensions = Vector(Float(timeline.width), Float(timeline.height))
        let limit = min(timeline.width, timeline.height) / 4
        let pad = Float(min(project.padding, limit))
        let border = project.videoInset(canvas: CGSize(width: timeline.width, height: timeline.height),
                                        source: CGSize(width: CVPixelBufferGetWidth(source),
                                                       height: CVPixelBufferGetHeight(source)))
        inset = Vector(Float(border.width), Float(border.height))
        shadow = Float(project.shadow) / 100
        let inner = dimensions - 2 * inset
        let crop = frame.cropCenter(for: project)
        size = dimensions
        step = 1 / (inner * frame.scale)
        origin = crop - dimensions * 0.5 * step
        cursor = (Vector(frame.cursor_x, frame.cursor_y) - origin) / step
        click = (Vector(frame.click_x, frame.click_y) - origin) / step
        cursorScale = frame.cursor_visible == 0 ? 0 :
            frame.cursor_scale * max(0.65, dimensions.x / 1920) * frame.scale
        ringAge = Float(frame.click_age_ms) / 400
        padding = pad
        radius = min(Float(min(project.radius, limit)), min(inner.x, inner.y) / 2)
        top = color(project.top)
        bottom = color(project.bottom)
        source601 = uses601(source)
        passthrough = frame.scale <= 1.0001 && pad == 0 && radius == 0 && source601 == 0 &&
            CVPixelBufferGetWidth(source) == timeline.width &&
            CVPixelBufferGetHeight(source) == timeline.height ? 1 : 0
    }

    mutating func placeWebcam(_ buffer: CVPixelBuffer) {
        let ratio = Float(CVPixelBufferGetHeight(buffer)) / Float(CVPixelBufferGetWidth(buffer))
        let inset = padding + 16
        let width = min(max(32, size.x * 0.22), max(2, size.x - 2 * inset), max(2, size.y - 2 * inset) / ratio)
        let height = width * ratio
        webcam = Rect(max(0, size.x - inset - width), max(0, size.y - inset - height), width, height)
        webcam601 = uses601(buffer)
    }
}

private final class Captions {
    private var cache: [String: MTLTexture] = [:]

    func texture(_ text: String, device: MTLDevice, width: Int) throws -> MTLTexture {
        if let texture = cache[text] { return texture }
        let fontSize = max(14, CGFloat(width) * 0.03)
        let font = CTFontCreateWithName("PingFangSC-Medium" as CFString, fontSize, nil)
        var alignment = CTTextAlignment.center
        let paragraph = withUnsafeBytes(of: &alignment) { raw -> CTParagraphStyle in
            var setting = CTParagraphStyleSetting(
                spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size,
                value: raw.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            .init(kCTParagraphStyleAttributeName as String): paragraph
        ]
        let string = NSAttributedString(string: text, attributes: attrs)
        let setter = CTFramesetterCreateWithAttributedString(string)
        let available = CGSize(width: CGFloat(width) * 0.86, height: 8192)
        let range = CFRange(location: 0, length: 0)
        let bounds = CTFramesetterSuggestFrameSizeWithConstraints(setter, range, nil, available, nil)
        let horizontal = ceil(fontSize * 0.55)
        let vertical = ceil(fontSize * 0.32)
        let w = Int(ceil(bounds.width) + horizontal * 2) + 2
        let h = Int(ceil(bounds.height) + vertical * 2) + 2
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
            width: w, height: h, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                    bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data else { throw ExportError("字幕图层创建失败") }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let radius = fontSize * 0.38
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setFillColor(red: 0.06, green: 0.07, blue: 0.11, alpha: 0.74)
        context.fillPath()
        let path = CGPath(rect: rect.insetBy(dx: horizontal, dy: vertical), transform: nil)
        CTFrameDraw(CTFramesetterCreateFrame(setter, range, path, nil), context)
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: bytes, bytesPerRow: w * 4)
        cache[text] = texture
        return texture
    }
}

final class Shader {
    let device: MTLDevice
    let pipeline: MTLComputePipelineState
    let queue: MTLCommandQueue

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw ExportError("找不到 Metal 设备") }
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw ExportError("无法建立 Metal 合成队列") }
        self.queue = queue
        let directory = Bundle.main.executableURL!.deletingLastPathComponent()
        let source = try String(contentsOf: directory.appendingPathComponent("Compose.metal"), encoding: .utf8)
        let system = ProcessInfo.processInfo
        let key = source + device.name + system.operatingSystemVersionString
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let files = FileManager.default
        let cache = system.environment["DUOJING_METAL_CACHE"].map { URL(fileURLWithPath: $0) }
            ?? files.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("shuangjing")
        let url = cache.appendingPathComponent("metal-\(digest).bin")
        let library = try device.makeLibrary(source: source, options: nil)
        guard let function = library.makeFunction(name: "compose_nv12") else {
            throw ExportError("未找到合成着色器")
        }
        let descriptor = MTLComputePipelineDescriptor()
        descriptor.computeFunction = function
        let stored = MTLBinaryArchiveDescriptor()
        stored.url = url
        if files.fileExists(atPath: url.path),
           let archive = try? device.makeBinaryArchive(descriptor: stored) {
            descriptor.binaryArchives = [archive]
            if let cached = try? device.makeComputePipelineState(descriptor: descriptor,
                    options: .failOnBinaryArchiveMiss, reflection: nil) {
                pipeline = cached
                return
            }
        }
        descriptor.binaryArchives = []
        if let archive = try? device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor()) {
            do {
                try archive.addComputePipelineFunctions(descriptor: descriptor)
                descriptor.binaryArchives = [archive]
                try files.createDirectory(at: cache, withIntermediateDirectories: true)
                try archive.serialize(to: url)
            } catch {
                logLine("着色器缓存未写入，继续本次渲染。")
            }
        }
        pipeline = try device.makeComputePipelineState(descriptor: descriptor, options: [], reflection: nil)
    }
}

/// Source surfaces and their CV wrappers must outlive GPU execution. Metal
/// retains the MTLTextures, but that alone does not retain a pooled IOSurface.
private final class Surfaces {
    let cache: CVMetalTextureCache
    var wrappers: [CVMetalTexture] = []
    var buffers: [CVPixelBuffer] = []

    init(cache: CVMetalTextureCache) { self.cache = cache }

    func texture(_ buffer: CVPixelBuffer, plane: Int = 0) throws -> MTLTexture {
        let planar = CVPixelBufferIsPlanar(buffer)
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
        var wrapper: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil,
            plane == 0 ? .r8Unorm : .rg8Unorm, width, height, plane, &wrapper)
        guard status == 0, let wrapper, let texture = CVMetalTextureGetTexture(wrapper) else {
            throw ExportError("视频平面无法映射到 Metal（\(status)）")
        }
        wrappers.append(wrapper)
        if plane == 0 { buffers.append(buffer) }
        return texture
    }
}

final class Compositor {
    private let shader: Shader
    private let cache: CVMetalTextureCache
    private let captions = Captions()
    private let mask: PersonMask?
    private let pool: OutputPool
    private let timeline: Timeline
    private let placeholder: MTLTexture
    private let wallpaper: MTLTexture?
    private var submittedFrames = 0

    init(shader: Shader, timeline: Timeline, cutout: Int32?) throws {
        self.shader = shader
        self.timeline = timeline
        var cache: CVMetalTextureCache?
        let device = shader.device
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == 0, let cache,
              let placeholder = device.makeTexture(descriptor: .texture2DDescriptor(
                  pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)) else {
            throw ExportError("无法建立 Metal 合成队列")
        }
        self.cache = cache
        self.placeholder = placeholder
        wallpaper = try timeline.project.wallpaperURL.map { url in
            try Self.loadWallpaper(url: url, timeline: timeline, device: device)
        }
        pool = try OutputPool(timeline: timeline)
        if let cutout {
            guard timeline.project.webcamURL != nil, let mask = PersonMask(device: cutout) else {
                throw ExportError("请先添加画中画，并选择可用的抠像设备。")
            }
            self.mask = mask
        } else {
            mask = nil
        }
    }

    private static func loadWallpaper(url: URL, timeline: Timeline, device: MTLDevice) throws -> MTLTexture {
        let name = url.lastPathComponent
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ExportError("无法读取背景图片「\(name)」")
        }
        let maxSide = max(1, min(4096, max(timeline.width, timeline.height)))
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ExportError("背景图片「\(name)」解码失败")
        }
        let w = timeline.width
        let h = timeline.height
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let bytes = context.data else {
            throw ExportError("背景图片「\(name)」画布初始化失败")
        }
        let (tr, tg, tb) = StudioProject.rgb(timeline.project.top)
        let (br, bg, bb) = StudioProject.rgb(timeline.project.bottom)
        let colors = [
            CGColor(colorSpace: srgb, components: [CGFloat(tr) / 255, CGFloat(tg) / 255, CGFloat(tb) / 255, 1])!,
            CGColor(colorSpace: srgb, components: [CGFloat(br) / 255, CGFloat(bg) / 255, CGFloat(bb) / 255, 1])!,
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: srgb, colors: colors, locations: [0, 1]) {
            // CoreGraphics Y 轴向上：顶部在 y = h，底部在 y = 0，写入纹理后第 0 行为画面顶部。
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(h)), end: .zero, options: [])
        }
        let scale = max(CGFloat(w) / CGFloat(max(1, image.width)), CGFloat(h) / CGFloat(max(1, image.height)))
        let drawW = CGFloat(image.width) * scale
        let drawH = CGFloat(image.height) * scale
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (CGFloat(w) - drawW) * 0.5, y: (CGFloat(h) - drawH) * 0.5, width: drawW, height: drawH))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false
        )
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw ExportError("背景图片「\(name)」纹理创建失败")
        }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: w * 4)
        return texture
    }

    func submit(index: Int, frame: CameraFrameC, source: CVPixelBuffer, webcam: CVPixelBuffer?,
                completion: @escaping (Result<CVPixelBuffer, Error>, Double) -> Void) throws {
        let output = try pool.allocate()
        let surfaces = Surfaces(cache: cache)
        var params = Composition(timeline, frame: frame, source: source)
        var textures = try [surfaces.texture(source), surfaces.texture(source, plane: 1),
                            surfaces.texture(output), surfaces.texture(output, plane: 1)]
        if let webcam {
            params.placeWebcam(webcam)
            textures.append(try surfaces.texture(webcam))
            textures.append(try surfaces.texture(webcam, plane: 1))
            if let mask {
                textures.append(try surfaces.texture(mask.segment(webcam)))
                params.useMask = 1
            } else {
                textures.append(placeholder)
            }
        } else {
            textures.append(contentsOf: [placeholder, placeholder, placeholder])
        }
        let time = timeline.sourceTime(index)
        let text = timeline.project.captions
            .filter { $0.start <= time && time < $0.end }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if text.isEmpty {
            textures.append(placeholder)
        } else {
            let layer = try captions.texture(text, device: shader.device, width: timeline.width)
            let left = (timeline.width - layer.width) / 2
            let top = timeline.height - layer.height - max(12, timeline.height / 20)
            params.caption = Rect(Float(left), Float(top), Float(layer.width), Float(layer.height))
            textures.append(layer)
        }
        textures.append(wallpaper ?? placeholder)
        guard let command = shader.queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw ExportError("无法创建 Metal 命令缓冲区")
        }
        encoder.setComputePipelineState(shader.pipeline)
        for (slot, texture) in textures.enumerated() { encoder.setTexture(texture, index: slot) }
        encoder.setBytes(&params, length: MemoryLayout<Composition>.stride, index: 0)
        let grid = MTLSize(width: timeline.width / 2, height: timeline.height / 2, depth: 1)
        let group = MTLSize(width: shader.pipeline.threadExecutionWidth, height: 8, depth: 1)
        encoder.dispatchThreads(grid, threadsPerThreadgroup: group)
        encoder.endEncoding()
        command.addCompletedHandler { command in
            withExtendedLifetime(surfaces) {
                if command.status == .completed {
                    completion(.success(output), command.gpuEndTime - command.gpuStartTime)
                } else {
                    completion(.failure(command.error ?? ExportError("GPU 合成失败")), 0)
                }
            }
        }
        command.commit()
        submittedFrames += 1
        if submittedFrames % 60 == 0 {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }
}
