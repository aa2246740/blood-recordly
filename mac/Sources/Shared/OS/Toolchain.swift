import Foundation

/// 外部工具定位：python3、ffmpeg/ffprobe、scripts/studio.py 与两个引擎动态库。
/// 优先使用 .app/Contents/Resources 中打包的脚本，其次回退到开发目录（.build/双镜.app 的上两级）。
struct Toolchain: Equatable {
    var python: URL?
    var ffmpeg: URL?
    var ffprobe: URL?
    /// 运行 CLI 的根目录（其下有 scripts/studio.py 与 .build/*.dylib）
    var studioRoot: URL?
    var bloodLibrary: URL?
    var rustLibrary: URL?
    var bundled: Bool = false

    static let systemSearchPath = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    /// 构建时若设置 DUOJING_MEDIA_BIN，ffmpeg/ffprobe 会被复制到 Resources/bin/，运行时优先使用。
    static var privateBin: URL? {
        guard let res = Bundle.main.resourceURL?.appendingPathComponent("bin", isDirectory: true) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: res.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return res
    }

    static var searchPath: [String] {
        (privateBin.map { [$0.path] } ?? []) + systemSearchPath
    }

    /// 子进程环境：显式补上 Homebrew 路径（GUI 应用默认 PATH 不含它）。
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var merged: [String] = []
        for p in searchPath + existing where !merged.contains(p) { merged.append(p) }
        env["PATH"] = merged.joined(separator: ":")
        env["PYTHONIOENCODING"] = "utf-8"
        env["PYTHONUNBUFFERED"] = "1"
        // 应用资源已经签名，不能让 Python 在脚本旁写入 __pycache__。
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["LANG"] = env["LANG"] ?? "zh_CN.UTF-8"
        return env
    }

    var studioScript: URL? { studioRoot?.appendingPathComponent("scripts/studio.py") }

    var nativeExporter: URL? {
        guard let buildDir = studioRoot?.appendingPathComponent(".build", isDirectory: true) else { return nil }
        let binary = buildDir.appendingPathComponent("duojing-export")
        let shader = buildDir.appendingPathComponent("Compose.metal")
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: binary.path), fm.fileExists(atPath: shader.path) else { return nil }
        return binary
    }

    var isReady: Bool { problems.isEmpty }

    func issues(for engine: RenderEngine, format: OutputFormat) -> [String] {
        if engine == .metal && format == .mp4 {
            if nativeExporter == nil || rustLibrary == nil {
                return [L.t("硬件导出器或运镜库缺失，请重新构建应用。", "Hardware exporter or camera library is missing. Please rebuild the app.")]
            }
            return []
        }
        let selected: RenderEngine = engine == .metal ? .rust : engine
        var issues = externalIssues
        if selected == .rust && rustLibrary == nil { issues.append(L.t("缺少 Rust 引擎库", "Missing Rust engine library")) }
        if selected == .blood && bloodLibrary == nil { issues.append(L.t("缺少 Blood 引擎库", "Missing Blood engine library")) }
        return issues
    }

    private var externalIssues: [String] {
        var out: [String] = []
        if python == nil { out.append(L.t("未找到 python3（brew install python）", "Missing python3 (brew install python)")) }
        if ffmpeg == nil { out.append(L.t("未找到 ffmpeg（brew install ffmpeg）", "Missing ffmpeg (brew install ffmpeg)")) }
        if ffprobe == nil { out.append(L.t("未找到 ffprobe（随 ffmpeg 安装）", "Missing ffprobe (bundled with ffmpeg)")) }
        if studioRoot == nil { out.append(L.t("未找到渲染脚本 scripts/studio.py", "Missing scripts/studio.py")) }
        return out
    }

    var problems: [String] { issues(for: .metal, format: .mp4) }

    static func which(_ name: String) -> URL? {
        let fm = FileManager.default
        for dir in searchPath {
            let p = dir + "/" + name
            if fm.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
        }
        return nil
    }

    static func isStudioRoot(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("scripts/studio.py").path)
            || FileManager.default.isExecutableFile(atPath: url.appendingPathComponent(".build/duojing-export").path)
    }

    /// 候选根目录：自定义覆盖 → 应用内 Resources → 应用所在仓库 → 环境变量。
    static func candidateRoots(bundle: Bundle = .main, override: String? = nil) -> [(URL, Bool)] {
        var out: [(URL, Bool)] = []
        if let o = override, !o.isEmpty { out.append((URL(fileURLWithPath: (o as NSString).expandingTildeInPath), false)) }
        if let res = bundle.resourceURL { out.append((res, true)) }
        // 开发：仓库/.build/双镜.app → 仓库
        let appURL = bundle.bundleURL
        out.append((appURL.deletingLastPathComponent().deletingLastPathComponent(), false))
        if let env = ProcessInfo.processInfo.environment["SHUANGJING_ROOT"] {
            out.append((URL(fileURLWithPath: env), false))
        }
        out.append((URL(fileURLWithPath: FileManager.default.currentDirectoryPath), false))
        return out
    }

    static func detect(bundle: Bundle = .main, override: String? = nil) -> Toolchain {
        var t = Toolchain()
        t.python = which("python3")
        t.ffmpeg = which("ffmpeg")
        t.ffprobe = which("ffprobe")
        for (root, bundled) in candidateRoots(bundle: bundle, override: override) where isStudioRoot(root) {
            t.studioRoot = root.standardizedFileURL
            t.bundled = bundled
            break
        }
        if let r = t.studioRoot {
            let fm = FileManager.default
            let b = r.appendingPathComponent(".build/blood.dylib")
            let rs = r.appendingPathComponent(".build/rust.dylib")
            t.bloodLibrary = fm.fileExists(atPath: b.path) ? b : nil
            t.rustLibrary = fm.fileExists(atPath: rs.path) ? rs : nil
        }
        return t
    }
}
