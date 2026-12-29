import AppKit
import AVFoundation
import ScreenCaptureKit

/// 可录制内容目录：显示器、窗口与麦克风。
@MainActor
final class CaptureCatalog: ObservableObject {
    struct DisplayOption: Identifiable, Hashable {
        let id: CGDirectDisplayID
        let name: String
        let frame: CGRect            // Quartz 全局坐标（点）
        let display: SCDisplay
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
    @Published var loadedOnce = false
    private(set) var excluded: [SCRunningApplication] = []

    func reload() async {
        loading = true
        defer { loading = false; loadedOnce = true }
        microphones = await Task.detached { Self.discoverMicrophones() }.value
        guard CGPreflightScreenCaptureAccess() else {
            errorMessage = "允许录屏后，就能在这里预览并选择屏幕和窗口。"
            return
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let ownPID = ProcessInfo.processInfo.processIdentifier
            excluded = content.applications.filter { $0.processID == ownPID }
            let screens = NSScreen.screens
            displays = content.displays.map { d in
                let name = screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == d.displayID }?
                    .localizedName ?? "显示器 \(d.displayID)"
                return DisplayOption(id: d.displayID, name: "\(name)（\(Int(d.frame.width))×\(Int(d.frame.height))）",
                                     frame: d.frame, display: d)
            }
            windows = content.windows.compactMap { w in
                guard w.windowLayer == 0, w.frame.width >= 120, w.frame.height >= 80,
                      let app = w.owningApplication, app.processID != ownPID else { return nil }
                let appName = app.applicationName.isEmpty ? app.bundleIdentifier : app.applicationName
                guard !appName.isEmpty else { return nil }
                return WindowOption(id: w.windowID, appName: appName, title: w.title ?? "", frame: w.frame,
                                    pid: app.processID, window: w)
            }.sorted { ($0.appName, $0.title) < ($1.appName, $1.title) }
            errorMessage = nil
        } catch {
            displays = []
            windows = []
            errorMessage = "请在系统设置中允许 metal-rec 录屏，然后重新打开应用。"
        }
    }

    nonisolated static func discoverMicrophones() -> [MicOption] {
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
        return session.devices.map { MicOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func icon(for pid: pid_t) -> NSImage? {
        pid == getpid() ? NSApp.applicationIconImage : NSRunningApplication(processIdentifier: pid)?.icon
    }
}

/// 录制源
enum CaptureTarget {
    case display(CaptureCatalog.DisplayOption)
    case window(CaptureCatalog.WindowOption)
    case region(CaptureCatalog.DisplayOption, CGRect)   // 区域为显示器局部坐标（点，左上角原点）

    var summary: String {
        switch self {
        case .display(let d): return "整个显示器 · \(d.name)"
        case .window(let w): return "窗口 · \(w.label)"
        case .region(_, let r): return "区域 · \(Int(r.width))×\(Int(r.height))"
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
