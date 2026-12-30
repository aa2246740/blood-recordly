import Foundation
import Metal
import CoreGraphics
import ImageIO

struct Optics {
    var camera = SIMD4<Float>(0, 0, 0, 2)
    var scan = SIMD4<Float>(0, 0, 0, 1)
    var light = SIMD4<Float>(0, 1, 0, 1)
    var clean = SIMD4<Float>.zero

    mutating func protect(_ r: CGRect) {
        clean = SIMD4(Float(r.minX), Float(r.minY), Float(r.maxX), Float(r.maxY))
    }
}

final class Renderer {
    private let queue: MTLCommandQueue
    private let isolate, gaussian, expose: MTLComputePipelineState
    private let plate, output: MTLTexture
    private let bloom: [(MTLTexture, MTLTexture)]
    private let inputBuffer, outputBuffer: MTLBuffer
    let canvas: Plates

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commandQueue = device.makeCommandQueue()
        else { throw StudioError("请在支持 Metal 的 Mac 上渲染") }
        queue = commandQueue
        logStudio("渲染设备 \(device.name)")
        let source = try String(contentsOfFile: "promo/FilmPost.metal", encoding: .utf8)
        let lib = try device.makeLibrary(source: source, options: nil)
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = lib.makeFunction(name: name) else { throw StudioError(name) }
            return try device.makeComputePipelineState(function: function)
        }
        isolate = try pipeline("isolate")
        gaussian = try pipeline("gaussian")
        expose = try pipeline("expose")
        func surface(_ usage: MTLTextureUsage) throws -> (MTLBuffer, MTLTexture) {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: width, height: height, mipmapped: false)
            desc.usage = usage
            desc.storageMode = .shared
            guard let buffer = device.makeBuffer(length: width * height * 4, options: .storageModeShared),
                  let tex = buffer.makeTexture(descriptor: desc, offset: 0, bytesPerRow: width*4)
            else { throw StudioError("无法创建共享帧缓冲区") }
            return (buffer, tex)
        }
        (inputBuffer, plate) = try surface(.shaderRead)
        (outputBuffer, output) = try surface(.shaderWrite)
        canvas = try Plates(inputBuffer.contents())
        bloom = try [2, 12].map { scale in
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                width: width/scale, height: height/scale, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            guard let a = device.makeTexture(descriptor: d), let b = device.makeTexture(descriptor: d)
            else { throw StudioError("无法创建光晕纹理") }
            return (a, b)
        }
    }
    func composite(_ look: Optics) throws -> Data {
        canvas.c.flush()
        guard let buffer = queue.makeCommandBuffer() else { throw StudioError("创建渲染队列失败") }
        func pass(_ kernel: MTLComputePipelineState, _ textures: [MTLTexture],
                  axis: UInt32? = nil, params: Optics? = nil) throws {
            guard let encoder = buffer.makeComputeCommandEncoder(), let dest = textures.last
            else { throw StudioError("Metal 编码失败") }
            encoder.setComputePipelineState(kernel)
            for (index, tex) in textures.enumerated() { encoder.setTexture(tex, index: index) }
            if var v = axis { encoder.setBytes(&v, length: 4, index: 0) }
            if var v = params { encoder.setBytes(&v, length: MemoryLayout<Optics>.stride, index: 0) }
            encoder.dispatchThreads(MTLSize(width: dest.width,height: dest.height,depth: 1),
                threadsPerThreadgroup: MTLSize(width: kernel.threadExecutionWidth,height: 8,depth: 1))
            encoder.endEncoding()
        }
        for (i, pair) in bloom.enumerated() {
            let (a,b) = pair
            try pass(isolate, [i == 0 ? plate : bloom[0].0, a])
            try pass(gaussian, [a,b], axis: 0)
            try pass(gaussian, [b,a], axis: 1)
        }
        try pass(expose, [plate,bloom[0].0,bloom[1].0,output], params: look)
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }
        // Consumed synchronously by the pipe before composite is called again.
        return Data(bytesNoCopy: outputBuffer.contents(), count: outputBuffer.length, deallocator: .none)
    }
}

// Read each source in presentation order. The comparison file has two 1080p images
// stacked vertically. Only the lower image is allowed onto the product plate.
final class Player {
    private let handle: FileHandle
    private let process = Process()
    private var index = -1
    private var lastFrame: CGImage?
    private let w, h: Int
    init(_ url: URL, comparison: Bool, frames: Int) throws {
        w = comparison ? width : 640
        h = comparison ? height : 360
        let stream = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let crop = comparison ? "crop=1920:1080:0:1080,scale=in_color_matrix=bt709" : "scale=640:360"
        process.arguments = ["ffmpeg","-nostdin","-loglevel","error","-i",url.path,"-an",
            "-vf", "\(crop),settb=1/60,setpts=N","-r","60","-frames:v",String(frames),
            "-fps_mode","cfr","-f","rawvideo","-pix_fmt","bgra","pipe:1"]
        process.standardOutput = stream
        process.standardError = FileHandle.standardError
        handle = stream.fileHandleForReading
        try process.run()
    }
    func read(_ desired: Int) throws -> CGImage {
        if desired == index, let lastFrame { return lastFrame }
        precondition(desired > index)
        let bytes = w * h * 4
        var data = Data()
        while index < desired {
            data.removeAll(keepingCapacity: true)
            while data.count < bytes {
                guard let part = try handle.read(upToCount: bytes-data.count), !part.isEmpty
                else { throw StudioError("解码素材失败，第 \(index+1) 帧") }
                data.append(part)
            }
            index += 1
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: w*4, space: rgb, bitmapInfo: CGBitmapInfo(rawValue: bitmap),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw StudioError("无法读取画面") }
        lastFrame = image
        return image
    }
    deinit {
        try? handle.close()
        process.waitUntilExit()
    }
}

struct Inputs {
    struct Trial: Decodable { let tool: String; let ids: [Int] }
    struct Key: Decodable { let scale, click_age_ms: Double }
    let bar, picker, editor, inspector, sheet: CGImage
    let root: URL
    let codeCrop: CGImage
    let gaps: [Set<Int>]
    let motion: [Key]
    init(_ folder: URL, language: Language) throws {
        root = folder
        let env = ProcessInfo.processInfo.environment
        let buildRoot = folder.deletingLastPathComponent()
        let ui: URL
        if language == .en {
            let preferred = env["PROMO_UI_EN"].map { URL(fileURLWithPath: $0) }
                ?? buildRoot.appendingPathComponent("ui-shots-en")
            if FileManager.default.fileExists(atPath: preferred.appendingPathComponent("05_floating_launch_bar.png").path) {
                ui = preferred
            } else {
                ui = env["PROMO_UI"].map { URL(fileURLWithPath: $0) }
                    ?? buildRoot.appendingPathComponent("ui-shots")
            }
        } else {
            ui = (env["PROMO_UI_ZH"] ?? env["PROMO_UI"]).map { URL(fileURLWithPath: $0) }
                ?? buildRoot.appendingPathComponent("ui-shots")
        }
        func shot(_ name: String, _ w: Int = 2560, _ h: Int = 1600) throws -> CGImage {
            let url = ui.appendingPathComponent(name + ".png")
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(src, 0, options),
                  image.width == w, image.height == h
            else { throw StudioError("需要 \(w)×\(h) 的原生截图 \(url.path)") }
            return image
        }
        func barShot(_ name: String) throws -> CGImage {
            let url = ui.appendingPathComponent(name + ".png")
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(src, 0, options),
                  image.height == 104, (900...1600).contains(image.width)
            else { throw StudioError("需要高度 104 的浮条截图 \(url.path)") }
            return image
        }
        bar = try barShot("05_floating_launch_bar")
        picker = try shot("01_capture_hud")
        editor = try shot("02_editor_overview")
        inspector = try shot("03_editor_zoom_tab")
        sheet = try shot("04_export_sheet")
        guard let src = CGImageSourceCreateWithURL(folder.appendingPathComponent("frames/code_2x.png") as CFURL, nil),
              let frame = CGImageSourceCreateImageAtIndex(src,0,nil),
              let crop = frame.cropping(to: rect(0,864,1136,864))
        else { throw StudioError("缺少真实画质裁切图") }
        codeCrop = crop
        let json = JSONDecoder()
        motion = try json.decode([Key].self, from: Data(contentsOf: folder.appendingPathComponent("camera_short.json")))
        let captures = try json.decode([Trial].self, from: Data(contentsOf: folder.appendingPathComponent("record_results.json")))
        gaps = try ["dual","recordly","mac"].map { tool in
            guard let ids = captures.first(where: { $0.tool == tool })?.ids,
                  let a = ids.min(), let b = ids.max() else { throw StudioError("缺少录屏样本 \(tool)") }
            return Set((a...b).filter { !ids.contains($0) }.map { $0-a })
        }
    }
}
