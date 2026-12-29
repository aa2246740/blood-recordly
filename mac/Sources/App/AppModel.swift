import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let saveProject = Notification.Name("shuangjing.saveProject")
    static let exportVideo = Notification.Name("shuangjing.exportVideo")
    static let newRecording = Notification.Name("shuangjing.newRecording")
}

enum AppScreen: Equatable {
    case welcome
    case record
    case editor
}

enum ExportPhase: Equatable {
    case idle
    case running
    case done(URL)
    case failed(String)
}

/// 主界面状态：工程、素材探测、预览与导出。
@MainActor
final class AppModel: ObservableObject {
    @Published var screen: AppScreen = .welcome
    @Published var project: StudioProject?
    @Published var projectURL: URL?
    @Published var dirty = false
    @Published var sourceDuration: Double = 0
    @Published var sourceSize = CGSize.zero
    @Published var sourceFPS: Double = 30
    @Published var trace: [TraceSample] = []
    @Published var motion = MotionTimeline.empty
    @Published var playhead: Double = 0
    @Published var playing = false
    @Published var engine: RenderEngine = .metal
    @Published var encoderProfile: EncoderProfile = .auto
    @Published var outputFormat: OutputFormat = .mp4
    @Published var cutout = false
    @Published var toolchain = Toolchain.detect()
    @Published var previewImage: NSImage?
    @Published var previewBusy = false
    @Published var previewError: String?
    @Published var exportPhase: ExportPhase = .idle
    @Published var exportLog: [String] = []
    @Published var status: String = "就绪"
    @Published var alert: String?
    @Published var showExport = false

    let recorder = ScreenRecorder()
    let catalog = CaptureCatalog()
    /// 菜单栏与录制结束回调共用同一入口，即使主窗口已关闭也能打开。
    var revealWindow: (() -> Void)?
    private var exporter: ProcessRunner?
    private var recorderObservation: AnyCancellable?

    init() {
        // 菜单和窗口直接读取录制器的当前状态，无需维护第二份标记。
        recorderObservation = recorder.$phase.dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    private var previewTask: Task<Void, Never>?
    private var previewToken = 0
    private var probeTask: Task<Void, Never>?

    var studio: StudioCLI { StudioCLI(toolchain: toolchain) }

    var clipEnd: Double {
        guard let p = project else { return 0 }
        return p.effectiveEnd(duration: sourceDuration)
    }

    func refreshToolchain() {
        toolchain = Toolchain.detect(override: UserDefaults.standard.string(forKey: AppFiles.studioOverrideKey))
    }

    func markDirty() {
        dirty = true
        if let project { playhead = project.previewTime(playhead, sourceDuration: sourceDuration) }
        rebuildMotion()
        schedulePreview()
    }

    func confirmLeavingProject() -> Bool {
        guard dirty, let project else { return true }
        let prompt = NSAlert()
        let name = projectURL?.lastPathComponent ?? project.inputURL.lastPathComponent
        prompt.messageText = "要保存对「\(name)」的修改吗？"
        prompt.informativeText = "放弃后，这次修改将无法恢复。"
        prompt.addButton(withTitle: "保存")
        prompt.addButton(withTitle: "放弃修改").hasDestructiveAction = true
        prompt.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        switch prompt.runModal() {
        case .alertFirstButtonReturn:
            save()
            return !dirty
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func leaveEditor(for target: AppScreen) {
        guard confirmLeavingProject() else { return }
        playing = false
        // 录制设置页可以返回已保存的工程。放弃的修改不能再作为已保存内容显示。
        if dirty || target == .welcome {
            probeTask?.cancel()
            previewTask?.cancel()
            previewBusy = false
            project = nil
            projectURL = nil
            dirty = false
        }
        screen = target
    }

    func openVideo(_ url: URL) {
        guard confirmLeavingProject() else { return }
        var p = StudioProject(inputURL: url)
        p.normalize()
        adopt(p, file: nil)
        status = "已打开视频：\(url.lastPathComponent)"
    }

    @discardableResult
    func openProject(_ url: URL) -> Bool {
        guard confirmLeavingProject() else { return false }
        do {
            let p = try StudioProject.load(from: url)
            adopt(p, file: url)
            AppFiles.noteRecent(url)
            status = "已打开工程：\(url.lastPathComponent)"
            return true
        } catch {
            alert = error.localizedDescription
            return false
        }
    }

    private func adopt(_ p: StudioProject, file: URL?) {
        project = p
        projectURL = file
        dirty = file == nil
        playhead = p.start
        playing = false
        previewImage = nil
        previewError = nil
        screen = .editor
        reloadAssets()
    }

    func reloadAssets() {
        probeTask?.cancel()
        guard let p = project else { return }
        let input = p.inputURL
        let traceURL = p.traceURL
        probeTask = Task { [weak self] in
            let probed = await MediaProbe.probe(input)
            let samples: [TraceSample]
            if let traceURL {
                samples = (try? TraceCSV.load(traceURL)) ?? []
            } else {
                samples = []
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.sourceDuration = probed.duration
                self.sourceSize = probed.size
                self.sourceFPS = probed.fps
                self.trace = samples
                self.playhead = self.project?.previewTime(self.playhead, sourceDuration: probed.duration) ?? 0
                self.rebuildMotion()
                self.schedulePreview()
                if !probed.exists {
                    self.status = "找不到源视频：\(input.lastPathComponent)"
                }
            }
        }
    }

    func rebuildMotion() {
        guard let p = project else { motion = .empty; return }
        let w = Int(sourceSize.width)
        let h = Int(sourceSize.height)
        let dur = max(0, clipEnd - p.start)
        motion = MotionTimeline.build(project: p, trace: trace, width: w, height: h, duration: dur, engine: engine)
    }

    func setPlayhead(_ t: Double) {
        guard let p = project else { return }
        playhead = p.previewTime(t, sourceDuration: sourceDuration)
        schedulePreview()
    }

    func togglePlay() {
        playing.toggle()
        if playing { tick() }
    }

    private func tick() {
        guard playing, let p = project else { return }
        let step = 1.0 / Double(max(1, p.fps))
        let next = p.previewTime(playhead + step * p.speed, sourceDuration: sourceDuration)
        if next <= playhead {
            playhead = p.start
            playing = false
            schedulePreview()
            return
        }
        playhead = next
        schedulePreview(delay: 0.04)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
            await MainActor.run { self?.tick() }
        }
    }

    func schedulePreview(delay: Double = 0.18) {
        previewToken += 1
        let token = previewToken
        previewTask?.cancel()
        guard project != nil else { return }
        previewTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await self?.runPreview(token: token)
        }
    }

    private func runPreview(token: Int) async {
        guard let p = project else { return }
        previewBusy = true
        let time = p.previewTime(playhead, sourceDuration: sourceDuration)
        let engine = self.engine
        do {
            let data = try await studio.preview(project: p, time: time, engine: engine)
            guard token == previewToken else { return }
            if let img = NSImage(data: data) {
                previewImage = img
                previewError = nil
                status = "\(engine.displayName) 预览 · \(TimeFormat.clock(time))"
            } else {
                previewError = "预览图片无法解码"
            }
        } catch is CancellationError {
            return
        } catch {
            guard token == previewToken else { return }
            previewError = error.localizedDescription
            status = "预览失败"
        }
        if token == previewToken { previewBusy = false }
    }

    func save(to url: URL? = nil) {
        guard var p = project else { return }
        let dest = url ?? projectURL
        guard let dest else {
            saveAs()
            return
        }
        do {
            p.normalize()
            try p.save(to: dest)
            project = p
            projectURL = dest
            dirty = false
            AppFiles.noteRecent(dest)
            status = "已保存 \(dest.lastPathComponent)"
        } catch {
            alert = "保存失败：\(error.localizedDescription)"
        }
    }

    func saveAs() {
        guard project != nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.duojing]
        panel.nameFieldStringValue = projectURL?.lastPathComponent ?? "未命名.duojing"
        panel.canCreateDirectories = true
        panel.title = "保存双镜工程"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var dest = url
        if dest.pathExtension.lowercased() != "duojing" {
            dest = dest.appendingPathExtension("duojing")
        }
        save(to: dest)
    }

    func beginExport() {
        guard project != nil else { return }
        if exporter == nil { cutout = false }
        showExport = true
    }

    func export(to destination: URL) {
        guard let p = project, exporter == nil else { return }
        let runner = ProcessRunner()
        exporter = runner
        exportPhase = .running
        let engine: RenderEngine = outputFormat == .gif && self.engine == .metal ? .rust : self.engine
        exportLog = ["正在用 \(engine.displayName) 导出 \(outputFormat.displayName)…"]
        let cutout = self.cutout && p.webcamURL != nil
        let profile = encoderProfile
        Task { [weak self] in
            guard let self else { return }
            defer { self.exporter = nil }
            do {
                let result = try await self.studio.export(project: p, to: destination, engine: engine,
                                                          runner: runner, cutout: cutout, encoder: profile) { line in
                    Task { @MainActor in
                        self.exportLog.append(line)
                        if self.exportLog.count > 40 { self.exportLog.removeFirst(self.exportLog.count - 40) }
                    }
                }
                await MainActor.run {
                    self.exportPhase = .done(destination)
                    self.status = String(format: "导出完成（%.1f 秒）", result.duration)
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.exportPhase = .failed("已取消")
                    self.status = "导出已取消"
                }
            } catch {
                await MainActor.run {
                    self.exportPhase = .failed(error.localizedDescription)
                    self.status = "导出失败"
                }
            }
        }
    }

    func cancelExport() { exporter?.cancel() }

    func acceptRecording(_ result: RecordingResult) {
        revealWindow?()
        guard openProject(result.projectURL) else { return }
        status = "录制完成 · \(TimeFormat.short(result.duration)) · \(result.clickCount) 次点击"
    }

    func chooseVideo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "打开视频"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openVideo(url)
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.duojing, .json]
        panel.allowsMultipleSelection = false
        panel.title = "打开双镜工程"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openProject(url)
    }

    func chooseFile(title: String, types: [UTType]) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        panel.title = title
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}

extension UTType {
    static let duojing = UTType(exportedAs: "local.duojing.project", conformingTo: .json)
}

enum MediaProbe: Sendable {
    struct Info: Sendable {
        var duration: Double
        var size: CGSize
        var fps: Double
        var exists: Bool
    }

    static func probe(_ url: URL) async -> Info {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return Info(duration: 0, size: .zero, fps: 30, exists: false)
        }
        let asset = AVURLAsset(url: url)
        var seconds = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? 0
        var size = CGSize.zero
        var fps = 30.0
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let range = try? await track.load(.timeRange), range.duration.seconds > 0 {
                seconds = range.duration.seconds
            }
            let natural = (try? await track.load(.naturalSize)) ?? .zero
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let t = natural.applying(transform)
            size = CGSize(width: abs(t.width), height: abs(t.height))
            let rate = (try? await track.load(.nominalFrameRate)) ?? 0
            if rate > 1 { fps = Double(rate) }
        }
        return Info(duration: seconds.isFinite ? seconds : 0, size: size, fps: fps, exists: true)
    }
}
