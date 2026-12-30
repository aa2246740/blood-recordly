import Foundation

enum CameraMode: String, CaseIterable {
    case recordly
    case classic

    var title: String {
        self == .recordly ? L.t("连续跟镜", "Smooth Follow") : L.t("经典放大", "Classic Zoom")
    }
}

/// 一段手动聚焦：在 [start, end) 原始时间内把镜头锁定到归一化坐标 (x, y)。
struct ManualFocus: Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var x: Double
    var y: Double

    func contains(_ t: Double) -> Bool { t >= start && t < end }
}

/// 一条字幕，时间为原始视频秒数。
struct Caption: Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
}

enum ProjectError: LocalizedError {
    case unreadable(String)
    case invalid(String)
    case missingInput

    var errorDescription: String? {
        switch self {
        case .unreadable(let m): return L.t("无法读取项目文件：\(m)", "Could not read project file: \(m)")
        case .invalid(let m): return L.t("项目文件格式不正确：\(m)", "Invalid project format: \(m)")
        case .missingInput: return L.t("项目文件缺少视频路径（input）。", "Project file is missing required video path (input).")
        }
    }
}

/// 共享工程格式（.duojing / .json），与 scripts/studio.py 读取的字段一一对应。
/// 内存中路径一律保存为绝对 URL，写盘时再按工程文件位置转成相对路径。
struct StudioProject: Equatable {
    static let fileExtension = "duojing"
    static let defaultTop = "#4657BA"
    static let defaultBottom = "#181531"
    static let maxSeconds = 86_400.0

    var inputURL: URL
    var traceURL: URL?
    var webcamURL: URL?
    var start: Double = 0
    var end: Double = 0          // 0 表示到视频结尾
    var speed: Double = 1
    var fps: Int = 30
    var width: Int = 0           // 0 表示原始宽度
    var zoom: Int = 175
    var padding: Int = 32
    var radius: Int = 20
    var shadow = 45
    var canvasAspect: Double = 0
    var wallpaperURL: URL?
    var webcamEnabled = true
    var top: String = StudioProject.defaultTop
    var bottom: String = StudioProject.defaultBottom
    var smoothing: Int = 65
    var cursor: Bool = true
    var autoZoom: Bool = true
    var cameraMode: CameraMode = .recordly
    var audio: Bool = true
    var manual: [ManualFocus] = []
    var captions: [Caption] = []
    /// 未识别字段原样保留（排序后的 JSON），保证与其他工具往返不丢数据。
    var extraJSON: Data = Data()

    init(inputURL: URL) { self.inputURL = inputURL.standardizedFileURL }

    static let knownKeys: Set<String> = [
        "input", "trace", "webcam", "start", "end", "speed", "fps", "width", "zoom", "padding",
        "shadow", "canvasAspect", "wallpaper", "webcamEnabled",
        "radius", "top", "bottom", "smoothing", "cursor", "autoZoom", "cameraMode", "audio", "manual", "captions",
    ]

    // MARK: 规范化

    private static func time(_ value: Double) -> Double {
        clamp(value.isFinite ? value : 0, 0, maxSeconds)
    }

    /// 把所有字段钳制到格式允许的范围内。
    mutating func normalize() {
        speed = Self.clamp(speed.isFinite ? speed : 1, 0.25, 4)
        fps = Self.clamp(fps, 1, 60)
        width = width <= 0 ? 0 : Self.clamp(width - width % 2, 16, 8192)
        zoom = Self.clamp(zoom, 100, 400)
        padding = Self.clamp(padding, 0, 8192)
        radius = Self.clamp(radius, 0, 8192)
        shadow = Self.clamp(shadow, 0, 100)
        if !(0.25...4).contains(canvasAspect) { canvasAspect = 0 }
        smoothing = Self.clamp(smoothing, 0, 95)
        start = Self.time(start)
        end = Self.time(end)
        if end > 0 && end <= start { end = 0 }
        top = Self.normalizedColor(top) ?? Self.defaultTop
        bottom = Self.normalizedColor(bottom) ?? Self.defaultBottom
        manual = manual.compactMap { m in
            var m = m
            m.start = Self.time(m.start); m.end = Self.time(m.end)
            guard m.end > m.start else { return nil }
            m.x = Self.clamp(m.x.isFinite ? m.x : 0.5, 0, 1)
            m.y = Self.clamp(m.y.isFinite ? m.y : 0.5, 0, 1)
            return m
        }.sorted { $0.start < $1.start }
        captions = captions.compactMap { c in
            var c = c
            c.start = Self.time(c.start); c.end = Self.time(c.end)
            guard c.end > c.start else { return nil }
            return c
        }.sorted { $0.start < $1.start }
    }

    /// 有效裁剪终点（end = 0 时取时长）。
    func effectiveEnd(duration: Double) -> Double {
        guard duration > 0 else { return end }
        if end <= 0 || end > duration { return duration }
        return end
    }

    func outputDuration(sourceDuration: Double) -> Double {
        max(0, effectiveEnd(duration: sourceDuration) - start) / speed
    }

    /// 临时工程按毫秒写盘。按 studio_project.Clip 的帧数公式求最后一帧的源时间。
    func previewTime(_ requested: Double, sourceDuration: Double) -> Double {
        let first = Self.round3(start)
        let end = Self.round3(self.end)
        let stop = end > first ? (sourceDuration > 0 ? min(end, sourceDuration) : end) : sourceDuration
        guard stop > first else { return first }
        let speed = Self.round3(self.speed)
        let lastIndex = max(0, ceil((stop - first) / speed * Double(fps) - 1e-6) - 1)
        return Self.clamp(requested, first, first + lastIndex * speed / Double(fps))
    }

    func manualFocus(at t: Double) -> ManualFocus? { manual.first { $0.contains(t) } }

    // MARK: 读写

    static func load(from url: URL) throws -> StudioProject {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw ProjectError.unreadable(error.localizedDescription) }
        return try decode(data, baseDirectory: url.deletingLastPathComponent())
    }

    static func decode(_ data: Data, baseDirectory: URL) throws -> StudioProject {
        let obj: Any
        do { obj = try JSONSerialization.jsonObject(with: data) } catch {
            throw ProjectError.invalid("不是合法的 JSON（\(error.localizedDescription)）")
        }
        guard let dict = obj as? [String: Any] else { throw ProjectError.invalid("顶层必须是对象") }
        guard let input = dict["input"] as? String, !input.isEmpty else { throw ProjectError.missingInput }

        var p = StudioProject(inputURL: resolve(input, base: baseDirectory))
        if let s = dict["trace"] as? String, !s.isEmpty { p.traceURL = resolve(s, base: baseDirectory) }
        if let s = dict["webcam"] as? String, !s.isEmpty { p.webcamURL = resolve(s, base: baseDirectory) }
        p.start = double(dict["start"]) ?? p.start
        p.end = double(dict["end"]) ?? p.end
        p.speed = double(dict["speed"]) ?? p.speed
        p.fps = int(dict["fps"]) ?? p.fps
        p.width = int(dict["width"]) ?? p.width
        p.zoom = int(dict["zoom"]) ?? p.zoom
        p.padding = int(dict["padding"]) ?? p.padding
        p.radius = int(dict["radius"]) ?? p.radius
        // 旧版未保存 shadow 字段的工程默认 0，保持兼容输出不变；新建工程默认 45。
        p.shadow = int(dict["shadow"]) ?? 0
        p.canvasAspect = double(dict["canvasAspect"]) ?? 0
        p.webcamEnabled = bool(dict["webcamEnabled"]) ?? true
        if let path = dict["wallpaper"] as? String, !path.isEmpty {
            p.wallpaperURL = resolve(path, base: baseDirectory)
        }
        p.top = (dict["top"] as? String) ?? p.top
        p.bottom = (dict["bottom"] as? String) ?? p.bottom
        p.smoothing = int(dict["smoothing"]) ?? p.smoothing
        p.cursor = bool(dict["cursor"]) ?? p.cursor
        p.autoZoom = bool(dict["autoZoom"]) ?? p.autoZoom
        if let mode = dict["cameraMode"] {
            guard let name = mode as? String, let value = CameraMode(rawValue: name) else {
                throw ProjectError.invalid("cameraMode 只能填 recordly 或 classic")
            }
            p.cameraMode = value
        }
        p.audio = bool(dict["audio"]) ?? p.audio
        if let arr = dict["manual"] as? [[String: Any]] {
            p.manual = arr.compactMap { m in
                guard let s = double(m["start"]), let e = double(m["end"]) else { return nil }
                return ManualFocus(start: s, end: e, x: double(m["x"]) ?? 0.5, y: double(m["y"]) ?? 0.5)
            }
        }
        if let arr = dict["captions"] as? [[String: Any]] {
            p.captions = arr.compactMap { c in
                guard let s = double(c["start"]), let e = double(c["end"]) else { return nil }
                return Caption(start: s, end: e, text: (c["text"] as? String) ?? "")
            }
        }
        let extras = dict.filter { !knownKeys.contains($0.key) }
        if !extras.isEmpty, let d = try? JSONSerialization.data(withJSONObject: extras, options: [.sortedKeys]) {
            p.extraJSON = d
        }
        p.normalize()
        return p
    }

    /// 生成 JSON 字典。relativeTo 为工程文件所在目录时，目录内的素材写相对路径；nil 时全部写绝对路径。
    func jsonObject(relativeTo base: URL?) -> [String: Any] {
        var d: [String: Any] = [:]
        if !extraJSON.isEmpty, let extras = try? JSONSerialization.jsonObject(with: extraJSON) as? [String: Any] {
            d.merge(extras) { a, _ in a }
        }
        d["input"] = Self.pathString(inputURL, base: base)
        if let t = traceURL { d["trace"] = Self.pathString(t, base: base) }
        if let w = webcamURL { d["webcam"] = Self.pathString(w, base: base) }
        d["start"] = Self.round3(start)
        d["end"] = Self.round3(end)
        d["speed"] = Self.round3(speed)
        d["fps"] = fps
        d["width"] = width
        d["zoom"] = zoom
        d["padding"] = padding
        d["radius"] = radius
        if shadow > 0 { d["shadow"] = shadow }
        if canvasAspect > 0 { d["canvasAspect"] = canvasAspect }
        if let wallpaperURL { d["wallpaper"] = Self.pathString(wallpaperURL, base: base) }
        if !webcamEnabled { d["webcamEnabled"] = false }
        d["top"] = top
        d["bottom"] = bottom
        d["smoothing"] = smoothing
        d["cursor"] = cursor
        d["autoZoom"] = autoZoom
        d["cameraMode"] = cameraMode.rawValue
        d["audio"] = audio
        d["manual"] = manual.map {
            ["start": Self.round3($0.start), "end": Self.round3($0.end),
             "x": Self.round4($0.x), "y": Self.round4($0.y)] as [String: Any]
        }
        d["captions"] = captions.map {
            ["start": Self.round3($0.start), "end": Self.round3($0.end), "text": $0.text] as [String: Any]
        }
        return d
    }

    func encoded(relativeTo base: URL?) throws -> Data {
        var data = try JSONSerialization.data(
            withJSONObject: jsonObject(relativeTo: base),
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }

    /// 原子写入工程文件。
    func save(to url: URL) throws {
        let data = try encoded(relativeTo: url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
    }

    // MARK: 工具

    static func resolve(_ path: String, base: URL) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL }
        return URL(fileURLWithPath: expanded, relativeTo: base).standardizedFileURL.absoluteURL
    }

    static func pathString(_ url: URL, base: URL?) -> String {
        let full = url.standardizedFileURL.path
        guard let base else { return full }
        let dir = base.standardizedFileURL.path.hasSuffix("/") ? base.standardizedFileURL.path : base.standardizedFileURL.path + "/"
        if full.hasPrefix(dir) { return String(full.dropFirst(dir.count)) }
        return full
    }

    static func normalizedColor(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespaces).uppercased()
        if !t.hasPrefix("#") { t = "#" + t }
        guard t.count == 7, t.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
        return t
    }

    /// "#RRGGBB" → (r, g, b) 0...255
    static func rgb(_ hex: String) -> (Int, Int, Int) {
        guard let n = normalizedColor(hex), let v = Int(n.dropFirst(), radix: 16) else { return (0, 0, 0) }
        return ((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF)
    }

    static func hex(r: Int, g: Int, b: Int) -> String {
        String(format: "#%02X%02X%02X", clamp(r, 0, 255), clamp(g, 0, 255), clamp(b, 0, 255))
    }

    static func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }
    static func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
    static func round4(_ v: Double) -> Double { (v * 10000).rounded() / 10000 }

    private static func double(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }
    private static func int(_ v: Any?) -> Int? {
        guard let d = double(v), d.isFinite else { return nil }
        return Int(exactly: d.rounded())
    }
    private static func bool(_ v: Any?) -> Bool? {
        if let n = v as? NSNumber { return n.boolValue }
        return nil
    }
}

extension StudioProject {
    /// 输出画面尺寸（像素），与渲染引擎一致：保持源宽高比，宽度为偶数。
    static func outputSize(sourceWidth: Int, sourceHeight: Int, targetWidth: Int) -> (Int, Int) {
        guard sourceWidth > 0, sourceHeight > 0 else { return (0, 0) }
        guard targetWidth > 0 else { return (sourceWidth, sourceHeight) }
        let w = max(16, targetWidth - targetWidth % 2)
        var h = Int((Double(w) * Double(sourceHeight) / Double(sourceWidth)).rounded())
        h -= h % 2
        return (w, max(16, h))
    }
}

extension StudioProject {
    var activeWebcam: URL? { webcamEnabled ? webcamURL : nil }

    func canvasSize(source: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return CGSize(width: 16, height: 9) }
        if canvasAspect == 0 && width == 0 {
            return CGSize(width: Int(source.width) & ~1, height: Int(source.height) & ~1)
        }
        let ratio = canvasAspect > 0 ? canvasAspect : source.width / source.height
        if canvasAspect > 0 && width == 0 {
            // 保持目标宽高比，长边按源长边并封顶 4096（避免 9:16 视网膜屏超出 VideoToolbox 硬件限制）。
            let maxLong = min(4096.0, max(source.width, source.height))
            if ratio >= 1 {
                let outputWidth = max(16, Int(maxLong) & ~1)
                let outputHeight = max(16, 2 * Int((Double(outputWidth) / ratio / 2).rounded(.toNearestOrEven)))
                return CGSize(width: outputWidth, height: outputHeight)
            } else {
                let outputHeight = max(16, Int(maxLong) & ~1)
                let outputWidth = max(16, 2 * Int((Double(outputHeight) * ratio / 2).rounded(.toNearestOrEven)))
                return CGSize(width: outputWidth, height: outputHeight)
            }
        }
        let outputWidth = width == 0 ? Int(source.width) & ~1 : width
        let outputHeight = max(16, 2 * Int((Double(outputWidth) / ratio / 2).rounded(.toNearestOrEven)))
        return CGSize(width: outputWidth, height: outputHeight)
    }

    func presetWidths(source: CGSize) -> [Int] {
        let portrait = canvasAspect == 0 ? source.width < source.height : canvasAspect < 1
        return portrait ? [0, 1080, 2160] : [0, 1920, 3840]
    }

    /// 预览和硬件导出共用同一套画布坐标。换成竖屏或方形时保留完整源画面。
    func videoInset(canvas: CGSize, source: CGSize) -> CGSize {
        let border = CGFloat(min(padding, Int(min(canvas.width, canvas.height)) / 4))
        guard canvasAspect > 0, source.width > 0, source.height > 0 else {
            return CGSize(width: border, height: border)
        }
        let scale = min((canvas.width - 2 * border) / source.width, (canvas.height - 2 * border) / source.height)
        return CGSize(width: (canvas.width - source.width * scale) / 2,
                      height: (canvas.height - source.height * scale) / 2)
    }
}
