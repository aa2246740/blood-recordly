import Foundation

enum RenderEngine: String, CaseIterable, Identifiable, Codable {
    case metal
    case blood
    case rust
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .metal: return L.t("硬件 Metal", "Hardware Metal")
        case .blood: return "Blood"
        case .rust: return "Rust"
        }
    }
    var detail: String {
        switch self {
        case .metal: return L.t("Rust 运镜 + Metal 合成", "Rust camera + Metal compositor")
        case .blood: return L.t("Blood 原生引擎", "Blood native engine")
        case .rust: return L.t("Rust 原生引擎", "Rust native engine")
        }
    }
}

enum EncoderProfile: String, CaseIterable {
    case auto, balanced, vt

    var title: String {
        switch self {
        case .auto: return L.t("极速多核", "Fast Multi-Core")
        case .balanced: return L.t("均衡压缩", "Balanced")
        case .vt: return L.t("省电硬件", "Power-Saving")
        }
    }
}

enum OutputFormat: String, CaseIterable, Identifiable {
    case mp4, gif
    var id: String { rawValue }
    var displayName: String { self == .mp4 ? L.t("MP4 视频", "MP4 Video") : L.t("GIF 动图", "GIF") }
}

struct StudioError: LocalizedError {
    var message: String
    var log: String = ""
    var errorDescription: String? { message }
}

/// 硬件引擎直接调用原生导出器，兼容引擎通过 studio.py 运行。所有调用都写一份临时工程（全部绝对路径），
/// 输出先写到目标目录内的临时文件，成功后再原子替换，避免半成品覆盖已有文件。
struct StudioCLI {
    var toolchain: Toolchain

    private func command(for engine: RenderEngine) throws -> (executable: URL, script: URL?, root: URL) {
        if engine == .metal {
            guard let root = toolchain.studioRoot, let binary = toolchain.nativeExporter else {
                throw StudioError(message: L.t("未找到硬件导出器，请重新构建应用。", "Hardware exporter not found. Please rebuild the app."))
            }
            return (binary, nil, root)
        }
        guard let py = toolchain.python else {
            throw StudioError(message: L.t("未找到 python3（可运行 brew install python）。", "python3 not found (try: brew install python)."))
        }
        guard toolchain.ffmpeg != nil, toolchain.ffprobe != nil else {
            throw StudioError(message: L.t("未找到 ffmpeg / ffprobe（可运行 brew install ffmpeg）。", "ffmpeg / ffprobe not found (try: brew install ffmpeg)."))
        }
        guard let root = toolchain.studioRoot, let script = toolchain.studioScript else {
            throw StudioError(message: L.t("未找到渲染脚本 scripts/studio.py。", "Render script scripts/studio.py not found."))
        }
        return (py, script, root)
    }

    static func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ShuangJing", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 写出供 CLI 使用的临时工程（绝对路径）。
    static func writeTemporaryProject(_ project: StudioProject, in dir: URL) throws -> URL {
        var normalized = project
        normalized.normalize()
        let url = dir.appendingPathComponent("project.json")
        let data = try JSONSerialization.data(withJSONObject: normalized.jsonObject(relativeTo: nil),
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
        return url
    }

    static func lastMeaningfulLines(_ text: String, count: Int = 6) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter {
                let trimmed = $0.trimmingCharacters(in: .whitespaces)
                return !trimmed.isEmpty && !trimmed.hasPrefix("渲染分段 ")
            }
        return lines.suffix(count).joined(separator: "\n")
    }

    private func arguments(_ args: [String], engine: RenderEngine, script: URL?) -> [String] {
        guard engine != .metal, let script else { return args }
        return [script.path] + args + ["--engine", engine.rawValue]
    }

    func exportArguments(script: URL?, project: URL, output: URL, engine: RenderEngine,
                         cutout: Bool = false, encoder: EncoderProfile = .auto) -> [String] {
        let args = ["export", project.path, output.path]
        let command = arguments(args, engine: engine, script: script)
        let profile = engine == .metal && encoder != .auto ? ["--encoder", encoder.rawValue] : []
        return command + profile + (cutout ? ["--cutout", "ane"] : [])
    }

    func previewArguments(script: URL?, project: URL, output: URL, engine: RenderEngine, time: Double) -> [String] {
        let args = ["preview", project.path, output.path]
        let command = arguments(args, engine: engine, script: script)
        return command + ["--time", String(max(0, time))]
    }

    /// 渲染单帧，返回 PNG 数据。
    func preview(project: StudioProject, time: Double, engine: RenderEngine, runner: ProcessRunner = ProcessRunner()) async throws -> Data {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let proj = try Self.writeTemporaryProject(project, in: dir)
        let (executable, script, root) = try command(for: engine)
        let out = dir.appendingPathComponent("frame.png")
        let arguments = previewArguments(script: script, project: proj, output: out, engine: engine, time: time)
        let result = try await runner.run(executable, arguments: arguments, cwd: root)
        if result.cancelled { throw CancellationError() }
        guard result.status == 0, let data = try? Data(contentsOf: out), !data.isEmpty else {
            let tail = Self.lastMeaningfulLines(result.stderr)
            throw StudioError(message: tail.isEmpty ? "\(engine.displayName) 预览失败（退出码 \(result.status)）" : tail, log: result.stderr)
        }
        return data
    }

    /// 导出成片。progress 收到 CLI stderr 的每一行。
    func export(project: StudioProject, to destination: URL, engine: RenderEngine, runner: ProcessRunner, cutout: Bool = false,
                encoder: EncoderProfile = .auto, onLine: (@Sendable (String) -> Void)? = nil) async throws -> ProcessRunner.Result {
        let dir = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let proj = try Self.writeTemporaryProject(project, in: dir)
        let fm = FileManager.default
        let destDir = destination.deletingLastPathComponent()
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let ext = destination.pathExtension.lowercased() == "gif" ? "gif" : "mp4"
        let selected: RenderEngine = ext == "gif" && engine == .metal ? .rust : engine
        let (executable, script, root) = try command(for: selected)
        let temp = destDir.appendingPathComponent(".双镜-导出中-\(UUID().uuidString.prefix(8)).\(ext)")
        defer {
            try? fm.removeItem(at: temp)
            try? fm.removeItem(at: temp.appendingPathExtension("part").appendingPathExtension(ext))
        }
        let arguments = exportArguments(script: script, project: proj, output: temp, engine: selected,
                                        cutout: cutout, encoder: encoder)
        let result = try await runner.run(executable, arguments: arguments, cwd: root, onLine: onLine)
        if result.cancelled { throw CancellationError() }
        guard result.status == 0, let size = (try? fm.attributesOfItem(atPath: temp.path))?[.size] as? NSNumber, size.intValue > 0 else {
            let tail = Self.lastMeaningfulLines(result.stderr)
            throw StudioError(message: tail.isEmpty ? "\(engine.displayName) 导出失败（退出码 \(result.status)）" : tail, log: result.stderr)
        }
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: destination)
        }
        return result
    }
}
