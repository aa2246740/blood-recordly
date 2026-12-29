import Foundation

/// 鼠标轨迹的一行：time_ms,x,y,click（x/y 归一化，左上角为原点）。
struct TraceSample: Equatable {
    var timeMs: Int
    var x: Double
    var y: Double
    var click: Bool
}

enum TraceError: LocalizedError {
    case badHeader
    case badRow(Int)
    var errorDescription: String? {
        switch self {
        case .badHeader: return "轨迹文件表头应为 time_ms,x,y,click"
        case .badRow(let n): return "轨迹文件第 \(n) 行格式错误"
        }
    }
}

enum TraceCSV {
    static let header = "time_ms,x,y,click"

    static func parse(_ text: String) throws -> [TraceSample] {
        var lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        lines.removeAll { $0.isEmpty }
        guard let first = lines.first else { return [] }
        let head = first.replacingOccurrences(of: "\u{FEFF}", with: "").replacingOccurrences(of: " ", with: "")
        guard head.lowercased() == header else { throw TraceError.badHeader }
        var out: [TraceSample] = []
        out.reserveCapacity(lines.count)
        var lastT = 0
        for (i, line) in lines.dropFirst().enumerated() {
            let f = line.split(separator: ",", omittingEmptySubsequences: false)
            guard f.count >= 4, let t = Int(f[0]), let x = Double(f[1]), let y = Double(f[2]),
                  let c = Int(f[3]), x.isFinite, y.isFinite else { throw TraceError.badRow(i + 2) }
            let tt = max(t, lastT)
            lastT = tt
            out.append(TraceSample(timeMs: tt, x: min(max(x, 0), 1), y: min(max(y, 0), 1), click: c != 0))
        }
        return out
    }

    static func load(_ url: URL) throws -> [TraceSample] {
        try parse(String(contentsOf: url, encoding: .utf8))
    }

    static func serialize(_ samples: [TraceSample]) -> String {
        var s = header + "\n"
        s.reserveCapacity(samples.count * 24)
        var lastT = 0
        for p in samples {
            let t = max(lastT, p.timeMs)
            lastT = t
            s += "\(t),\(fmt(p.x)),\(fmt(p.y)),\(p.click ? 1 : 0)\n"
        }
        return s
    }

    static func write(_ samples: [TraceSample], to url: URL) throws {
        try serialize(samples).data(using: .utf8)!.write(to: url, options: .atomic)
    }

    private static func fmt(_ v: Double) -> String {
        String(format: "%.5f", min(max(v, 0), 1))
    }
}

/// 把带宿主时钟时间戳的原始采样转成以视频首帧为 0 的轨迹。
enum TraceBuilder {
    struct RawSample {
        var host: Double      // 秒，CACurrentMediaTime 时钟
        var x: Double
        var y: Double
        var click: Bool
    }

    /// videoStart：视频第 0 帧对应的宿主时间。开始前最后一个位置会作为 0ms 的位置保留，
    /// 开始前的点击丢弃；时间戳保证非递减。
    static func build(_ raw: [RawSample], videoStart: Double, duration: Double? = nil) -> [TraceSample] {
        var out: [TraceSample] = []
        var before: RawSample?
        var lastT = 0
        let limitMs = duration.map { Int(($0 * 1000).rounded(.up)) }
        for r in raw {
            if r.host < videoStart { before = r; continue }
            if out.isEmpty, let b = before {
                out.append(TraceSample(timeMs: 0, x: b.x, y: b.y, click: false))
            }
            var t = Int(((r.host - videoStart) * 1000).rounded(.down))
            t = max(t, lastT)
            if let limitMs, t > limitMs { break }
            lastT = t
            out.append(TraceSample(timeMs: t, x: clamp01(r.x), y: clamp01(r.y), click: r.click))
        }
        if out.isEmpty, let b = before {
            out.append(TraceSample(timeMs: 0, x: clamp01(b.x), y: clamp01(b.y), click: false))
        }
        return out
    }

    private static func clamp01(_ v: Double) -> Double { min(max(v.isFinite ? v : 0, 0), 1) }
}

/// 把屏幕全局坐标（Quartz，左上角原点，单位点）映射到被录制内容的归一化坐标。
enum CaptureGeometry {
    static func normalize(point: CGPoint, in rect: CGRect) -> CGPoint {
        guard rect.width > 0, rect.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        let x = (point.x - rect.minX) / rect.width
        let y = (point.y - rect.minY) / rect.height
        return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }

    /// Cocoa 全局坐标（左下角原点）→ Quartz 全局坐标（左上角原点）。
    static func quartz(fromCocoa p: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryScreenHeight - p.y)
    }

    /// 计算录制像素尺寸：偶数、长边不超过 maxLongSide。
    static func pixelSize(points: CGSize, scale: CGFloat, maxLongSide: Int) -> (Int, Int) {
        var w = Double(points.width * scale)
        var h = Double(points.height * scale)
        let long = max(w, h)
        if long > Double(maxLongSide), long > 0 {
            let k = Double(maxLongSide) / long
            w *= k; h *= k
        }
        var wi = max(16, Int(w.rounded()))
        var hi = max(16, Int(h.rounded()))
        wi -= wi % 2; hi -= hi % 2
        return (wi, hi)
    }
}
