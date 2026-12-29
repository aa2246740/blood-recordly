// 本地演示帧的文字识别。只针对 Vision 主阶段指定设备，保留整次请求耗时。
import CoreML
import Foundation
import ImageIO
import Vision

func name(_ device: MLComputeDevice) -> String {
    switch device {
    case .cpu: return "cpu"
    case .gpu: return "gpu"
    case .neuralEngine: return "ane"
    @unknown default: return "other"
    }
}

func request() -> VNRecognizeTextRequest {
    let r = VNRecognizeTextRequest()
    r.recognitionLevel = .accurate
    r.recognitionLanguages = ["zh-Hans", "en-US"]
    r.usesLanguageCorrection = false
    return r
}

func benchmark() throws {
    let url = URL(fileURLWithPath: "docs/demo-input.png")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw NSError(domain: "请从仓库根目录运行，找不到演示图", code: 1)
    }
    let devices = try request().supportedComputeStageDevices[.main] ?? []
    var requests = ["auto": request()]
    for device in devices {
        let r = request()
        r.setComputeDevice(device, for: .main)
        guard r.computeDevice(for: .main).map(name) == name(device) else {
            throw NSError(domain: "Vision 未接受设备设置", code: 2)
        }
        requests[name(device)] = r
    }
    guard requests["ane"] != nil, requests["cpu"] != nil else {
        throw NSError(domain: "本机 Vision 未同时提供 CPU 和 ANE", code: 3)
    }
    func recognize(_ r: VNRecognizeTextRequest) throws -> ([String], Double) {
        try autoreleasepool {
            let handler = VNImageRequestHandler(cgImage: image)
            let start = DispatchTime.now().uptimeNanoseconds
            try handler.perform([r])
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            let lines = (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            guard !lines.isEmpty else { throw NSError(domain: "识别结果为空", code: 4) }
            return (lines, ms)
        }
    }
    let modes = requests.keys.sorted()
    var references = [String: [String]]()
    for mode in modes { references[mode] = try recognize(requests[mode]!).0 }
    var raw = [String: [Double]](), changes = [String: Int](), orders = [[String]]()
    for n in 0..<(modes.count * 4) {
        let offset = n % modes.count
        var order = Array(modes[offset...] + modes[..<offset])
        if (n / modes.count) % 2 == 1 { order.reverse() }
        orders.append(order)
        for mode in order {
            let (text, ms) = try recognize(requests[mode]!)
            raw[mode, default: []].append(ms)
            changes[mode, default: 0] += text == references[mode] ? 0 : 1
        }
    }
    let report: [String: Any] = [
        "input": url.lastPathComponent, "width": image.width, "height": image.height,
        "revision": request().revision, "stage": "main", "supported": devices.map(name),
        "languages": request().recognitionLanguages, "orders": orders, "raw_ms": raw,
        "median_ms": raw.mapValues { times -> Double in
            let sorted = times.sorted(), mid = times.count / 2
            return (sorted[mid - 1] + sorted[mid]) / 2
        },
        "lines": references.mapValues { $0.count },
        "same_text_as_cpu": references.mapValues { $0 == references["cpu"] },
        "changed_from_warmup": changes
    ]
    print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self))
}

do { try benchmark() } catch {
    FileHandle.standardError.write(Data("文字识别测试失败：\(error)\n".utf8))
    exit(1)
}
