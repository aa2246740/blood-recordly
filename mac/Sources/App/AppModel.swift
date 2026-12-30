import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum AppScreen { case record, editor }
enum InspectorTab { case appearance, motion, captions }

enum SourceMode: String, CaseIterable {
    case screen
    case window
    case region

    var title: String {
        switch self {
        case .screen: return L.t("全屏", "Screen")
        case .window: return L.t("窗口", "Window")
        case .region: return L.t("框选区域", "Area")
        }
    }

    var symbol: String {
        switch self {
        case .screen: return "display"
        case .window: return "macwindow"
        case .region: return "rectangle.dashed"
        }
    }
}

struct CaptureConfig: Equatable {
    var mode: SourceMode = .screen
    var displayID: CGDirectDisplayID?
    var windowID: CGWindowID?
    var region: CGRect?
    var systemAudio = true
    var microphone = false
    var micDeviceID: String?
    var fps = 60
    var countdown = 3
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
    @Published var screen: AppScreen = .record
    @Published var capture = CaptureConfig()
    @Published var floatingBarVisible = false
    @Published var sourcePickerVisible = false
    @Published private(set) var project: StudioProject?
    @Published var projectURL: URL?
    @Published var dirty = false
    @Published var sourceDuration: Double = 0
    @Published var sourceSize = CGSize.zero
    @Published var sourceFPS: Double = 30
    @Published var plan = CameraPlan()
    @Published var tab: InspectorTab = .appearance
    @Published var selection: UUID?
    @Published var engine: RenderEngine = .metal
    #if DUOJING_HAS_X264
    @Published var encoderProfile: EncoderProfile = .balanced
    #else
    @Published var encoderProfile: EncoderProfile = .vt
    #endif
    @Published var outputFormat: OutputFormat = .mp4
    @Published var cutout = false
    @Published var exportPhase: ExportPhase = .idle
    @Published var progress = 0.0
    @Published var alert: String?
    @Published var showExport = false
    @Published var previewError: String?
    @Published var undoStack: [StudioProject] = []
    @Published var redoStack: [StudioProject] = []
    let toolchain = Toolchain.detect()
    let playback = Playback()
    private var saved: StudioProject?
    private var editing = false
    private var grouped = false
    private var trace: [TraceSample] = []
    private var planTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private let planner = PreviewPlanner()
    private var partitions: [Int: Int] = [:]
    private(set) var exportStarted = Date()

    let recorder = ScreenRecorder()
    let hud = RecordingHUD()
    let catalog = CaptureCatalog()
    /// 菜单栏与录制结束回调共用同一入口，即使主窗口已关闭也能打开。
    var revealWindow: (() -> Void)?
    var hideMainWindow: (() -> Void)?
    private var exporter: ProcessRunner?
    private var recorderObservation: AnyCancellable?
    private var catalogObservation: AnyCancellable?
    private var languageObservation: AnyCancellable?

    init() {
        // 菜单和窗口直接读取录制器的当前状态，无需维护第二份标记。
        recorderObservation = recorder.$phase.dropFirst().receive(on: RunLoop.main).sink { [weak self] phase in
            guard let self else { return }
            self.objectWillChange.send()
            if phase == self.recorder.phase {
                self.hud.update(phase, recorder: self.recorder, model: self)
            }
            if phase == .idle && self.screen == .record {
                if self.hud.startedFromFloatingBar {
                    self.showFloatingLaunchBar()
                } else {
                    self.revealWindow?()
                }
            }
        }
        catalogObservation = catalog.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
            if self.floatingBarVisible && !self.recorder.isActive {
                self.hud.refreshLaunchBarSize()
                if self.sourcePickerVisible {
                    self.hud.refreshSourcePickerLayout()
                }
            }
        }
        languageObservation = L10n.shared.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
            if self.floatingBarVisible && !self.recorder.isActive {
                DispatchQueue.main.async {
                    self.hud.refreshLaunchBarSize()
                    if self.sourcePickerVisible {
                        self.hud.refreshSourcePickerLayout()
                    }
                }
            }
        }
    }

    var selectedDisplay: CaptureCatalog.DisplayOption? {
        catalog.displays.first { $0.id == capture.displayID } ?? catalog.displays.first
    }

    var selectedWindow: CaptureCatalog.WindowOption? {
        catalog.windows.first { $0.id == capture.windowID } ?? catalog.windows.first
    }

    var captureTarget: CaptureTarget? {
        switch capture.mode {
        case .screen: return selectedDisplay.map(CaptureTarget.display)
        case .window: return selectedWindow.map(CaptureTarget.window)
        case .region:
            guard let display = selectedDisplay, let region = capture.region else { return nil }
            return .region(display, region)
        }
    }

    var captureSourceName: String {
        switch capture.mode {
        case .screen:
            return selectedDisplay?.shortName ?? SourceMode.screen.title
        case .window:
            if let win = selectedWindow { return win.appName }
            return SourceMode.window.title
        case .region:
            return capture.region.map { "\(Int($0.width)) × \(Int($0.height))" } ?? SourceMode.region.title
        }
    }

    var clipEnd: Double { project?.effectiveEnd(duration: sourceDuration) ?? 0 }
    var focus: ManualFocus? { project?.manual.first { $0.id == selection } }
    var caption: Caption? { project?.captions.first { $0.id == selection } }
    var title: String {
        if project?.inputURL.lastPathComponent == "screen.mp4",
           project?.inputURL.deletingLastPathComponent().lastPathComponent == "demo" ||
           project?.inputURL.deletingLastPathComponent().lastPathComponent == "示例工程" {
            return L.t("示例项目", "Demo Project")
        }
        guard let file = projectURL else {
            return project?.inputURL.deletingPathExtension().lastPathComponent ?? L.t("未命名", "Untitled")
        }
        let name = file.deletingPathExtension().lastPathComponent
        return ["project", "工程", "项目"].contains(name) ? file.deletingLastPathComponent().lastPathComponent : name
    }

    func beginEdit() { editing = true }
    func endEdit() { editing = false; grouped = false }

    func binding<Value>(_ key: WritableKeyPath<StudioProject, Value>, in snapshot: StudioProject) -> Binding<Value> {
        Binding(get: { (self.project ?? snapshot)[keyPath: key] },
                set: { value in self.edit { $0[keyPath: key] = value } })
    }

    func edit(_ change: (inout StudioProject) -> Void) {
        guard let original = project else { return }
        var updated = original
        change(&updated)
        guard updated != original else { return }
        if !grouped {
            undoStack.append(original)
            if undoStack.count > 100 { undoStack.removeFirst() }
            grouped = editing
            redoStack.removeAll()
        }
        apply(updated)
    }

    func undo() {
        guard let current = project, let previous = undoStack.popLast() else { return }
        redoStack.append(current)
        apply(previous)
    }

    func redo() {
        guard let current = project, let next = redoStack.popLast() else { return }
        undoStack.append(current)
        apply(next)
    }

    private func apply(_ updated: StudioProject) {
        guard let old = project else { return }
        project = updated
        dirty = updated != saved
        if focus == nil && caption == nil { selection = nil }
        if old.webcamURL != updated.webcamURL { cutout = false }
        if old.start != updated.start || old.end != updated.end || old.speed != updated.speed ||
            old.audio != updated.audio || old.activeWebcam != updated.activeWebcam {
            playback.configure(updated, duration: sourceDuration)
        }
        if old.traceURL != updated.traceURL {
            loadAssets(updated, initial: false)
        } else if old.zoom != updated.zoom || old.smoothing != updated.smoothing ||
                    old.cursor != updated.cursor || old.autoZoom != updated.autoZoom ||
                    old.cameraMode != updated.cameraMode || old.manual != updated.manual ||
                    old.start != updated.start || old.end != updated.end || old.speed != updated.speed {
            rebuildPlan()
        }
    }

    func addBlock(caption: Bool) {
        guard let project, clipEnd > project.start else { return }
        let start = min(playback.position, max(project.start, clipEnd - 0.25))
        let end = min(clipEnd, start + (caption ? 2 : 1.5))
        playback.seek(start)
        if caption {
            let block = Caption(start: start, end: end, text: L.t("新字幕", "New Caption"))
            edit { $0.captions.append(block) }
            selection = block.id
            tab = .captions
        } else {
            let block = ManualFocus(start: start, end: end, x: 0.5, y: 0.5)
            edit { $0.manual.append(block) }
            selection = block.id
            tab = .motion
        }
    }

    func removeSelection() {
        guard let selection else { return }
        edit {
            $0.manual.removeAll { $0.id == selection }
            $0.captions.removeAll { $0.id == selection }
        }
    }

    func setFocus(_ point: CGPoint) {
        guard let id = focus?.id else { return }
        edit {
            guard let index = $0.manual.firstIndex(where: { $0.id == id }) else { return }
            $0.manual[index].x = point.x
            $0.manual[index].y = point.y
        }
    }

    func confirmLeavingProject() -> Bool {
        guard dirty, let project else { return true }
        let prompt = NSAlert()
        let name = projectURL?.lastPathComponent ?? project.inputURL.lastPathComponent
        prompt.messageText = L.t("要保存对「\(name)」的修改吗？", "Save changes to \"\(name)\"?")
        prompt.informativeText = L.t("放弃后，这次修改将无法恢复。", "Your unsaved changes will be lost.")
        prompt.addButton(withTitle: L.t("保存", "Save"))
        prompt.addButton(withTitle: L.t("不保存", "Don't Save")).hasDestructiveAction = true
        prompt.addButton(withTitle: L.t("取消", "Cancel")).keyEquivalent = "\u{1b}"
        switch prompt.runModal() {
        case .alertFirstButtonReturn:
            save()
            return !dirty
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func leaveEditor() {
        guard !recorder.isActive, !showExport, confirmLeavingProject() else { return }
        playback.load(nil)
        probeTask?.cancel()
        planTask?.cancel()
        project = nil
        undoStack.removeAll()
        redoStack.removeAll()
        projectURL = nil
        dirty = false
        screen = .record
    }

    func openDemo() {
        guard !recorder.isActive, !showExport, confirmLeavingProject(),
              let bundleProject = Bundle.main.url(forResource: "project", withExtension: "json", subdirectory: "demo") else { return }
        do {
            let fm = FileManager.default
            let srcDir = bundleProject.deletingLastPathComponent()
            let dstDir = AppFiles.recordingsFolder.appendingPathComponent("示例工程", isDirectory: true)
            try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
            for name in ["project.json", "trace.csv", "screen.mp4", "webcam.mov"] {
                let src = srcDir.appendingPathComponent(name)
                let dst = dstDir.appendingPathComponent(name)
                if fm.fileExists(atPath: src.path), !fm.fileExists(atPath: dst.path) {
                    try fm.copyItem(at: src, to: dst)
                }
            }
            let localProject = dstDir.appendingPathComponent("project.json")
            hideFloatingLaunchBar()
            adopt(try StudioProject.load(from: fm.fileExists(atPath: localProject.path) ? localProject : bundleProject), file: nil)
            saved = project
            dirty = false
            revealWindow?()
        } catch { alert = error.localizedDescription }
    }

    func openVideo(_ url: URL) {
        guard !recorder.isActive, !showExport, confirmLeavingProject() else { return }
        hideFloatingLaunchBar()
        var p = StudioProject(inputURL: url)
        p.normalize()
        adopt(p, file: nil)
        revealWindow?()
    }

    @discardableResult
    func openProject(_ url: URL) -> Bool {
        guard !recorder.isActive, !showExport, confirmLeavingProject() else { return false }
        do {
            hideFloatingLaunchBar()
            let p = try StudioProject.load(from: url)
            adopt(p, file: url)
            AppFiles.noteRecent(url)
            revealWindow?()
            return true
        } catch {
            alert = error.localizedDescription
            return false
        }
    }

    private func adopt(_ incoming: StudioProject, file: URL?) {
        planTask?.cancel()
        plan = CameraPlan()
        trace = []
        sourceDuration = 0
        sourceSize = .zero
        undoStack = []
        redoStack = []
        endEdit()
        selection = nil
        tab = .appearance
        cutout = false
        saved = file == nil ? nil : incoming
        project = incoming
        projectURL = file
        dirty = file == nil
        previewError = nil
        playback.load(incoming)
        screen = .editor
        loadAssets(incoming, initial: true)
    }

    private func loadAssets(_ incoming: StudioProject, initial: Bool) {
        probeTask?.cancel()
        probeTask = Task {
            let info = await MediaProbe.probe(incoming.inputURL)
            let samples = await planner.samples(incoming.traceURL)
            guard !Task.isCancelled, let project else { return }
            sourceDuration = info.duration
            sourceSize = info.size
            sourceFPS = info.fps
            trace = samples
            if info.duration <= 0 || info.size == .zero {
                previewError = L.t(
                    "无法播放「\(incoming.inputURL.lastPathComponent)」，请确认原视频还在。",
                    "Cannot play \"\(incoming.inputURL.lastPathComponent)\". Check that the source file still exists."
                )
                return
            }
            playback.configure(project, duration: info.duration)
            if initial { playback.seek(project.start) }
            rebuildPlan()
        }
    }

    private func rebuildPlan() {
        planTask?.cancel()
        guard let project, sourceDuration > 0 else { return }
        planTask = Task {
            do {
                let result = try await planner.build(project, duration: sourceDuration, trace: trace)
                if !Task.isCancelled { plan = result }
            } catch {
                if !Task.isCancelled { alert = error.localizedDescription }
            }
        }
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
            saved = p
            projectURL = dest
            dirty = false
            AppFiles.noteRecent(dest)
        } catch {
            alert = L.t("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)")
        }
    }

    func saveAs() {
        guard project != nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.duojing]
        panel.nameFieldStringValue = projectURL?.lastPathComponent ?? L.t("未命名.duojing", "Untitled.duojing")
        panel.canCreateDirectories = true
        panel.title = L.t("保存项目", "Save Project")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var dest = url
        if dest.pathExtension.lowercased() != "duojing" {
            dest = dest.appendingPathExtension("duojing")
        }
        save(to: dest)
    }

    func beginExport() {
        guard project != nil, exporter == nil else { return }
        playback.pause()
        exportPhase = .idle
        showExport = true
    }

    private func receiveProgress(_ line: String) {
        guard exportPhase == .running, line.hasPrefix("渲染") else { return }
        let parts = line.split(separator: " ")
        guard let counts = parts.last?.split(separator: "/"), counts.count == 2,
              let done = Int(counts[0]), let total = Int(counts[1]), total > 0 else { return }
        partitions[parts.count == 3 ? Int(parts[1]) ?? 0 : 0] = done
        progress = min(0.99, Double(partitions.values.reduce(0, +)) / Double(total))
    }

    func export(to destination: URL) {
        guard var project, exporter == nil else { return }
        let originals = [project.inputURL, project.webcamURL, project.traceURL, project.wallpaperURL, projectURL]
        guard !originals.contains(where: { $0?.standardizedFileURL == destination.standardizedFileURL }) else {
            exportPhase = .failed(L.t("请换个文件名，以免覆盖原素材。", "Choose a different file name to avoid overwriting source media."))
            return
        }
        project.webcamURL = project.activeWebcam
        let runner = ProcessRunner()
        exporter = runner
        partitions = [:]
        progress = 0
        exportStarted = Date()
        exportPhase = .running
        let selected = outputFormat == .gif && engine == .metal ? RenderEngine.rust : engine
        let useMask = cutout && project.webcamURL != nil
        Task { [self] in
            defer { exporter = nil }
            do {
                _ = try await StudioCLI(toolchain: toolchain).export(project: project, to: destination,
                    engine: selected, runner: runner, cutout: useMask, encoder: encoderProfile) { [weak self] line in
                        Task { @MainActor in self?.receiveProgress(line) }
                    }
                progress = 1
                exportPhase = .done(destination)
            } catch is CancellationError {
                exportPhase = .idle
            } catch {
                exportPhase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelExport() { exporter?.cancel() }

    func showRecordingControls() { hud.update(recorder.phase, recorder: recorder, model: self) }

    func showFloatingLaunchBar() {
        guard !recorder.isActive else { showRecordingControls(); return }
        hideMainWindow?()
        floatingBarVisible = true
        hud.showLaunchBar(model: self)
        if !catalog.loadedOnce && !catalog.loading {
            Task { await catalog.reload() }
        }
    }

    func hideFloatingLaunchBar() {
        sourcePickerVisible = false
        floatingBarVisible = false
        hud.hideLaunchBar()
    }

    func showSourcePicker(mode: SourceMode? = nil) {
        guard !recorder.isActive else { return }
        if let mode { capture.mode = mode }
        if !floatingBarVisible { showFloatingLaunchBar() }
        sourcePickerVisible = true
        hud.showSourcePicker(model: self) { [weak self] in
            self?.sourcePickerVisible = false
        }
        #if !STUDIO_SHOTS
        if !catalog.loading {
            Task { await catalog.reload() }
        }
        #endif
    }

    func closeSourcePicker() {
        sourcePickerVisible = false
        hud.closeSourcePicker()
    }

    func toggleSourcePicker() {
        if sourcePickerVisible {
            closeSourcePicker()
        } else {
            showSourcePicker()
        }
    }

    func toggleFloatingLaunchBar() {
        if recorder.isActive {
            showRecordingControls()
        } else if floatingBarVisible {
            hideFloatingLaunchBar()
        } else {
            showFloatingLaunchBar()
        }
    }

    func openStudioWindow(mode: SourceMode? = nil) {
        if let mode { capture.mode = mode }
        hideFloatingLaunchBar()
        if project == nil { screen = .record }
        revealWindow?()
    }

    func pickRegion(returnToFloatingBar: Bool) {
        Task { [weak self] in
            guard let self else { return }
            closeSourcePicker()
            if !catalog.loadedOnce && !catalog.loading { await catalog.reload() }
            guard let display = selectedDisplay else {
                if returnToFloatingBar {
                    showSourcePicker(mode: .region)
                } else {
                    alert = catalog.errorMessage ?? L.t("未检测到可用显示器，请先开启屏幕录制权限。", "No display available. Please allow Screen Recording access.")
                }
                return
            }
            let main = returnToFloatingBar ? nil : NSApp.keyWindow
            if returnToFloatingBar { hud.hideLaunchBar() } else { main?.orderOut(nil) }
            RegionPicker.pick(on: display.id) { [weak self] rect in
                guard let self else { return }
                if let rect {
                    self.capture.mode = .region
                    self.capture.displayID = display.id
                    self.capture.region = rect
                }
                if returnToFloatingBar {
                    self.showFloatingLaunchBar()
                } else {
                    main?.makeKeyAndOrderFront(nil)
                }
            }
        }
    }

    func startCurrentCapture(fromFloatingBar: Bool) {
        Task {
            #if !STUDIO_SHOTS
            if (!catalog.loadedOnce || catalog.needsPermission) && !catalog.loading { await catalog.reload() }
            #endif
            if capture.mode == .region && capture.region == nil {
                pickRegion(returnToFloatingBar: fromFloatingBar)
                return
            }
            guard let target = captureTarget else {
                if fromFloatingBar {
                    // 主窗口此时是隐藏的，不要把 alert 埋在主窗口里静默失败；直接弹出带权限/选源预览的悬浮面板。
                    showSourcePicker()
                } else {
                    alert = catalog.errorMessage ?? L.t("请先选择要录制的屏幕、窗口或区域。", "Please choose a display, window, or area to record.")
                    revealWindow?()
                }
                return
            }
            closeSourcePicker()
            let request = RecordingRequest(
                target: target,
                systemAudio: capture.systemAudio,
                microphone: capture.microphone,
                microphoneID: capture.microphone ? capture.micDeviceID : nil,
                fps: capture.fps,
                outputFolder: AppFiles.recordingsFolder
            )
            record(request, countdown: capture.countdown, fromFloatingBar: fromFloatingBar)
        }
    }

    func record(_ request: RecordingRequest, countdown: Int, fromFloatingBar: Bool = false) {
        sourcePickerVisible = false
        floatingBarVisible = false
        hud.start(fromFloatingBar: fromFloatingBar)
        recorder.start(request, countdown: countdown) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let recording):
                if self.hud.cancelled {
                    AppFiles.noteRecent(recording.projectURL)
                    if fromFloatingBar { self.showFloatingLaunchBar() } else { self.revealWindow?() }
                } else {
                    self.openProject(recording.projectURL)
                }
            case .failure(let error):
                self.alert = error.localizedDescription
                self.revealWindow?()
            }
        }
    }

    func chooseVideo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = L.t("导入视频", "Import Video")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openVideo(url)
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.duojing, .json]
        panel.allowsMultipleSelection = false
        panel.title = L.t("打开项目", "Open Project")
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


private actor PreviewPlanner {
    func samples(_ url: URL?) -> [TraceSample] {
        guard let url else { return [] }
        return (try? TraceCSV.load(url)) ?? []
    }

    func build(_ project: StudioProject, duration: Double, trace: [TraceSample]) throws -> CameraPlan {
        try Task.checkCancellation()
        return try CameraPlan.build(project: project, duration: duration, trace: trace)
    }
}
