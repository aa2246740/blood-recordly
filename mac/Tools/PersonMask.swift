// Vision 负责画中画人物分割。每次导出复用一个请求，按时间顺序处理帧。
import CoreML
import Foundation
import Vision

final class PersonMask {
    let request = VNGeneratePersonSegmentationRequest()
    let color = CGColorSpace(name: CGColorSpace.sRGB)!

    init?(device: Int32) {
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        if device == 0 { return }
        guard let choices = try? request.supportedComputeStageDevices[.main],
              let choice = choices.first(where: {
                  switch $0 {
                  case .neuralEngine: return device == 1
                  case .cpu: return device == 2
                  case .gpu: return device == 3
                  @unknown default: return false
                  }
              }) else { return nil }
        request.setComputeDevice(choice, for: .main)
    }

    func segment(_ image: CVPixelBuffer) throws -> CVPixelBuffer {
        try VNImageRequestHandler(cvPixelBuffer: image).perform([request])
        guard let result = request.results?.first?.pixelBuffer else {
            throw NSError(domain: "双镜", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "画中画人物分割失败"])
        }
        return result
    }

    // 0 表示调用失败，1 表示没有明显前景，2 表示存在前景。
    func apply(_ rgba: UnsafeMutablePointer<UInt8>, width: Int, height: Int) throws -> Int32 {
        let data = Data(bytes: rgba, count: width * height * 4)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                    bitsPerPixel: 32, bytesPerRow: width * 4, space: color,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false,
                    intent: .defaultIntent) else { return 0 }
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let mask = request.results?.first?.pixelBuffer,
              CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess else { return 0 }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask)?.assumingMemoryBound(to: UInt8.self) else {
            return 0
        }
        let mw = CVPixelBufferGetWidth(mask), mh = CVPixelBufferGetHeight(mask)
        let stride = CVPixelBufferGetBytesPerRow(mask)
        // 画中画是直通 RGBA。保留源素材的透明度和模型输出的半透明边缘。
        var maxAlpha: UInt8 = 0
        for y in 0..<height {
            let row = base + ((2 * y + 1) * mh / (2 * height)) * stride
            for x in 0..<width {
                let i = (y * width + x) * 4 + 3
                let alpha = row[(2 * x + 1) * mw / (2 * width)]
                rgba[i] = UInt8((Int(rgba[i]) * Int(alpha) + 127) / 255)
                maxAlpha = max(maxAlpha, rgba[i])
            }
        }
        return maxAlpha >= 128 ? 2 : 1
    }
}

// C 接口供 Python 的 ctypes 调用。0 自动，1 ANE，2 CPU，3 GPU。
@_cdecl("mask_create")
public func maskCreate(_ device: Int32) -> UnsafeMutableRawPointer? {
    guard let mask = PersonMask(device: device) else { return nil }
    return Unmanaged.passRetained(mask).toOpaque()
}

@_cdecl("mask_apply")
public func maskApply(_ handle: UnsafeMutableRawPointer, _ pixels: UnsafeMutablePointer<UInt8>,
                      _ count: Int, _ width: Int32, _ height: Int32) -> Int32 {
    guard width > 0, height > 0, count == Int(width) * Int(height) else { return 0 }
    let mask = Unmanaged<PersonMask>.fromOpaque(handle).takeUnretainedValue()
    return autoreleasepool {
        (try? mask.apply(pixels, width: Int(width), height: Int(height))) ?? 0
    }
}

@_cdecl("mask_release")
public func maskRelease(_ handle: UnsafeMutableRawPointer) {
    Unmanaged<PersonMask>.fromOpaque(handle).release()
}
