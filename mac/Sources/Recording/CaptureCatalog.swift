import AppKit
import AVFoundation
import ScreenCaptureKit

/// 可录制内容目录：显示器、窗口与麦克风。
@MainActor
final class CaptureCatalog: ObservableObject {
    struct DisplayOption: Identifiable, Hashable {
        let id: CGDirectDisplayID
        let rawName: String
        let isBuiltIn: Bool
        let frame: CGRect            // Quartz 全局坐标（点）
        let display: SCDisplay
        var shortName: String {
            isBuiltIn ? L.t("内置屏幕", "Built-in Display") : rawName
        }
        var name: String {
            "\(shortName)（\(Int(frame.width))×\(Int(frame.height))）"
        }
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    struct WindowOption: Identifiable, Hashable {
        let id: CGWindowID
        let appName: String
        let title: String
        let frame: CGRect
        let pid: pid_t
        let window: SCWindow
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
        var label: String { title.isEmpty ? appName : "\(appName) — \(title)" }
    }

    struct MicOption: Identifiable, Hashable {
        let id: String
        let name: String
    }

    @Published var displays: [DisplayOption] = []
    @Published var windows: [WindowOption] = []
    @Published var microphones: [MicOption] = []
    @Published var loading = false
    @Published var errorMessage: String?
    @Published var needsPermission = false
    @Published var loadedOnce = false
    private(set) var excluded: [SCRunningApplication] = []
    private static var iconCache: [pid_t: NSImage] = [:]

    func reload() async {
        loading = true
        defer { loading = false; loadedOnce = true }
        microphones = await Task.detached { Self.discoverMicrophones() }.value
        guard CGPreflightScreenCaptureAccess() else {
            displays = []
            windows = []
            needsPermission = true
            errorMessage = L.t(
                "开启「屏幕录制」权限后，即可实时预览画面并开始 60 fps 录屏。",
                "Allow Screen Recording access to preview displays and record at 60 fps."
            )
            return
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let ownPID = ProcessInfo.processInfo.processIdentifier
            excluded = content.applications.filter { $0.processID == ownPID }
            let screens = NSScreen.screens
            displays = content.displays.map { d in
                let builtIn = CGDisplayIsBuiltin(d.displayID) != 0
                let raw = screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == d.displayID }?
                    .localizedName ?? L.t("显示器 \(d.displayID)", "Display \(d.displayID)")
                return DisplayOption(id: d.displayID, rawName: raw, isBuiltIn: builtIn, frame: d.frame, display: d)
            }
            windows = content.windows.compactMap { w in
                guard w.windowLayer == 0, w.frame.width >= 120, w.frame.height >= 80,
                      let app = w.owningApplication, app.processID != ownPID else { return nil }
                let appName = app.applicationName.isEmpty ? app.bundleIdentifier : app.applicationName
                guard !appName.isEmpty else { return nil }
                return WindowOption(id: w.windowID, appName: appName, title: w.title ?? "", frame: w.frame,
                                    pid: app.processID, window: w)
            }.sorted { ($0.appName, $0.title) < ($1.appName, $1.title) }
            needsPermission = false
            errorMessage = nil
        } catch {
            displays = []
            windows = []
            needsPermission = true
            errorMessage = L.t(
                "请在「系统设置 → 隐私与安全性 → 录屏与系统录音」中允许 metal-rec，然后点击刷新。",
                "Enable metal-rec in System Settings → Privacy & Security → Screen & System Audio Recording, then refresh."
            )
        }
    }

    static func requestScreenCapturePermission() {
        let granted = CGRequestScreenCaptureAccess()
        if !granted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    nonisolated static func discoverMicrophones() -> [MicOption] {
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
        return session.devices.map { MicOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func icon(for pid: pid_t) -> NSImage? {
        if pid == getpid() { return NSApp.applicationIconImage }
        if let cached = iconCache[pid] { return cached }
        guard let icon = NSRunningApplication(processIdentifier: pid)?.icon else { return nil }
        if iconCache.count > 128 { iconCache.removeAll() }
        iconCache[pid] = icon
        return icon
    }
}

/// 录制源
enum CaptureTarget {
    case display(CaptureCatalog.DisplayOption)
    case window(CaptureCatalog.WindowOption)
    case region(CaptureCatalog.DisplayOption, CGRect)   // 区域为显示器局部坐标（点，左上角原点）

    var summary: String {
        switch self {
        case .display(let d): return L.t("全屏 · \(d.shortName)", "Display · \(d.shortName)")
        case .window(let w): return L.t("窗口 · \(w.label)", "Window · \(w.label)")
        case .region(_, let r): return L.t("区域 · \(Int(r.width))×\(Int(r.height))", "Area · \(Int(r.width))×\(Int(r.height))")
        }
    }
}

struct RecordingRequest {
    var target: CaptureTarget
    var systemAudio: Bool = true
    var microphone: Bool = false
    var microphoneID: String?
    var fps: Int = 60
    var showSystemCursor: Bool = false
    var maxLongSide: Int = 3840
    var outputFolder: URL
}

struct RecordingResult {
    var folder: URL
    var videoURL: URL
    var traceURL: URL?
    var projectURL: URL
    var duration: Double
    var clickCount: Int
}
