import ScreenCaptureKit
import SwiftUI

enum SourceMode: String, CaseIterable {
    case screen = "整个屏幕"
    case window = "单个窗口"
    case region = "自选区域"

    var symbol: String {
        switch self {
        case .screen: return "display"
        case .window: return "macwindow"
        case .region: return "rectangle.dashed"
        }
    }
}

struct CaptureStudioView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var catalog: CaptureCatalog
    @ViewState var mode: SourceMode = .screen
    @ViewState private var displayID: CGDirectDisplayID?
    @ViewState private var windowID: CGWindowID?
    @ViewState private var region: CGRect?
    @ViewState private var systemAudio = true
    @ViewState private var microphone = false
    @ViewState private var device: String?
    @ViewState private var fps = 60
    @ViewState private var countdown = 3
    @ViewState private var recent = false
    @ViewState private var sourceList = false

    private var display: CaptureCatalog.DisplayOption? {
        catalog.displays.first { $0.id == displayID } ?? catalog.displays.first
    }
    private var window: CaptureCatalog.WindowOption? {
        catalog.windows.first { $0.id == windowID } ?? catalog.windows.first
    }

    private var target: CaptureTarget? {
        switch mode {
        case .screen: return display.map(CaptureTarget.display)
        case .window: return window.map(CaptureTarget.window)
        case .region:
            guard let display, let region else { return nil }
            return .region(display, region)
        }
    }

    private var sourceName: String {
        switch mode {
        case .screen: return display?.name.components(separatedBy: "（").first ?? mode.rawValue
        case .window: return window?.appName ?? mode.rawValue
        case .region: return region.map { "\(Int($0.width)) × \(Int($0.height))" } ?? mode.rawValue
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 20) {
                Text("选择录制内容").font(.system(size: 25, weight: .semibold))
                Segments(value: $mode, choices: SourceMode.allCases.map { ($0, $0.rawValue, $0.symbol) }, height: 36)
                    .frame(width: 400)
            }
            .padding(.top, 14)
            GeometryReader { proxy in
                sources(available: proxy.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.vertical, 22).padding(.horizontal, 50)
            if mode == .region, display != nil {
                Button(region == nil ? "在屏幕上框选区域" : "重新框选", action: pickRegion)
                    .buttonStyle(StudioButton()).padding(.bottom, 14)
            }
            hud
                .padding(.bottom, 32)
        }
        .background {
            RadialGradient(colors: [Theme.color("#1C2333"), Theme.ink], center: .center,
                           startRadius: 0, endRadius: 630).allowsHitTesting(false)
        }
        .task {
            if !catalog.loadedOnce && !model.recorder.isActive { await catalog.reload() }
        }
        .onDisappear { catalog.loadedOnce = false }
        .onChange(of: display?.id) { _, _ in region = nil }
        .onChange(of: mode) { _, _ in region = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !model.recorder.isActive && catalog.loadedOnce && !catalog.loading {
                Task { await catalog.reload() }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Brand()
            Spacer()
            SymbolButton(icon: "arrow.clockwise", title: "刷新来源") { Task { await catalog.reload() } }
            Button { recent.toggle() } label: { Label("最近工程", systemImage: "clock.arrow.circlepath") }
                .buttonStyle(StudioButton(plain: true))
                .popover(isPresented: $recent, arrowEdge: .bottom) {
                    RecentProjects(model: model, presented: $recent)
                }
            Button(action: model.chooseProject) { Label("打开工程", systemImage: "folder") }
                .buttonStyle(StudioButton())
        }
        .padding(.leading, 92).padding(.trailing, 22).frame(height: 58)
    }

    @ViewBuilder private func sources(available: CGSize) -> some View {
        let single = mode == .window ? catalog.windows.count == 1 : catalog.displays.count == 1
        if let message = catalog.errorMessage {
            VStack(spacing: 18) {
                Image(systemName: "display.badge.checkmark").font(.system(size: 44)).foregroundStyle(Theme.ice)
                Text(message).foregroundStyle(Theme.muted)
                Button("允许录屏") {
                    if CGRequestScreenCaptureAccess() { Task { await catalog.reload() } }
                    else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }.buttonStyle(StudioButton(highlighted: true, height: 34))
            }
        } else if catalog.loading && !catalog.loadedOnce {
            ProgressView()
        } else if (mode == .window ? catalog.windows.isEmpty : catalog.displays.isEmpty) {
            Text("暂时没有可录制的\(mode == .window ? "窗口" : "屏幕")").foregroundStyle(Theme.muted)
        } else if single {
            sourceCards(large: true)
                .frame(width: max(180, min(available.width, 740, (available.height - 58) * 1.65)))
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 540), spacing: 20)], spacing: 22) {
                    sourceCards(large: false)
                }
                .padding(6)
            }
        }
    }

    @ViewBuilder private func sourceCards(large: Bool) -> some View {
        if mode == .window {
            ForEach(catalog.windows) { item in
                SourceCard(title: item.label, size: item.frame.size, icon: CaptureCatalog.icon(for: item.pid),
                           symbol: mode.symbol, selected: item.id == window?.id, large: large,
                           filter: { SCContentFilter(desktopIndependentWindow: item.window) }) {
                    windowID = item.id
                }.id("window-\(item.id)")
            }
        } else {
            ForEach(catalog.displays) { item in
                SourceCard(title: item.name.components(separatedBy: "（").first ?? item.name,
                           size: item.frame.size, icon: nil, symbol: mode.symbol,
                           selected: item.id == display?.id, large: large, filter: {
                    SCContentFilter(display: item.display, excludingApplications: catalog.excluded, exceptingWindows: [])
                }) { displayID = item.id }
                .id("display-\(item.id)")
            }
        }
    }

    private var hud: some View {
        HStack(spacing: 10) {
            Button { sourceList.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: mode.symbol).foregroundStyle(Theme.ice)
                    Text(sourceName).lineLimit(1).frame(maxWidth: 115)
                    Image(systemName: "chevron.up").font(.system(size: 9))
                }
            }
            .buttonStyle(StudioButton(height: 36, radius: 18))
            .popover(isPresented: $sourceList, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(SourceMode.allCases, id: \.self) { option in
                        Button { mode = option; sourceList = false } label: {
                            Label(option.rawValue, systemImage: option.symbol).frame(width: 116, alignment: .leading)
                        }.buttonStyle(StudioButton(plain: true))
                    }
                }.padding(8)
            }
            Theme.separator.frame(height: 25)
            HStack(spacing: 0) {
                audioButton("麦克风", enabled: $microphone, on: "mic.fill", off: "mic.slash")
                Menu {
                    Button("系统默认") { device = nil; microphone = true }
                    ForEach(catalog.microphones) { input in
                        Button {
                            device = input.id
                            microphone = true
                        } label: {
                            if input.id == device { Label(input.name, systemImage: "checkmark") }
                            else { Text(input.name) }
                        }
                    }
                } label: { Image(systemName: "chevron.down").font(.system(size: 10)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("选择麦克风")
            }
            audioButton("系统声音", enabled: $systemAudio, on: "speaker.wave.2.fill", off: "speaker.slash")
            Theme.separator.frame(height: 25)
            menu(title: countdown == 0 ? "无" : "\(countdown) 秒", icon: "timer", selection: $countdown,
                 options: [(0, "无倒计时"), (3, "3 秒"), (5, "5 秒")])
            menu(title: "\(fps) fps", icon: "film", selection: $fps, options: [(60, "60 fps"), (30, "30 fps")])
            Theme.separator.frame(height: 25)
            Button(action: model.chooseVideo) { Label("导入视频", systemImage: "square.and.arrow.down") }
                .buttonStyle(StudioButton(plain: true))
            Button(action: model.openDemo) { Label("打开示例", systemImage: "play.rectangle") }
                .buttonStyle(StudioButton(plain: true))
            Button(action: start) {
                HStack(spacing: 8) {
                    Circle().fill(.white).frame(width: 12, height: 12)
                    Text("开始录制").font(.system(size: 14, weight: .semibold))
                }.padding(.horizontal, 8)
            }
            .buttonStyle(StudioButton(highlighted: true, height: 42, radius: 24))
            .disabled(target == nil).shadow(color: Theme.orange.opacity(0.25), radius: 10)
        }
        .padding(10)
        .background(Theme.color("#1C1E24").opacity(0.94), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.15)).allowsHitTesting(false))
        .contentShape(Capsule())
        .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
        .fixedSize()
    }

    private func audioButton(_ title: String, enabled: Binding<Bool>, on: String, off: String) -> some View {
        Button { enabled.wrappedValue.toggle() } label: {
            Image(systemName: enabled.wrappedValue ? on : off).font(.system(size: 16, weight: .medium))
                .frame(width: 23)
                .foregroundStyle(enabled.wrappedValue ? Theme.ice : Theme.muted)
        }.buttonStyle(StudioButton(plain: true, height: 36))
            .help((enabled.wrappedValue ? "关闭" : "打开") + title).accessibilityLabel(title)
    }

    private func menu(title: String, icon: String, selection: Binding<Int>, options: [(Int, String)]) -> some View {
        Menu {
            ForEach(options, id: \.0) { value, name in
                Button { selection.wrappedValue = value } label: {
                    if selection.wrappedValue == value { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }
            }
        } label: {
            Label(title, systemImage: icon).font(.system(size: 12, weight: .medium)).monospacedDigit()
                .padding(.horizontal, 10).frame(height: 34).background(.white.opacity(0.055), in: Capsule())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    private func pickRegion() {
        guard let display else { return }
        let main = NSApp.keyWindow
        main?.orderOut(nil)
        RegionPicker.pick(on: display.id) { rect in
            main?.makeKeyAndOrderFront(nil)
            if let rect { region = rect }
        }
    }

    private func start() {
        guard let target else { return }
        let request = RecordingRequest(target: target, systemAudio: systemAudio, microphone: microphone,
                                       microphoneID: microphone ? device : nil, fps: fps,
                                       outputFolder: AppFiles.recordingsFolder)
        model.record(request, countdown: countdown)
    }
}

private struct SourceCard: View {
    let title: String
    let size: CGSize
    let icon: NSImage?
    let symbol: String
    let selected: Bool
    let large: Bool
    let filter: () -> SCContentFilter
    let action: () -> Void
    @ViewState private var thumbnail: CGImage?
    @ViewState private var unavailable = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11).fill(Theme.panel)
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
                    } else if unavailable {
                        Label("预览暂不可用", systemImage: symbol).foregroundStyle(Theme.muted)
                    } else { ProgressView().controlSize(.small) }
                }
                .aspectRatio(1.7, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 11))
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(selected ? Theme.orange : Theme.line, lineWidth: selected ? 2 : 1))
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 22))
                            .foregroundStyle(.white, Theme.orange).shadow(radius: 4).padding(14)
                    }
                }
                HStack(spacing: 7) {
                    if let icon { Image(nsImage: icon).resizable().frame(width: 18, height: 18) }
                    else { Image(systemName: symbol).foregroundStyle(Theme.ice) }
                    Text(title).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 10)
                    Text("\(Int(size.width)) × \(Int(size.height))").font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                }.padding(.horizontal, 5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: large) {
            let config = SCStreamConfiguration()
            let dimensions = CaptureGeometry.pixelSize(points: size, scale: 2, maxLongSide: large ? 1500 : 750)
            config.width = dimensions.0
            config.height = dimensions.1
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let source = filter()
            while !Task.isCancelled {
                if let image = try? await SCScreenshotManager.captureImage(contentFilter: source, configuration: config) {
                    thumbnail = image
                } else { unavailable = true }
                try? await Task.sleep(for: .seconds(large ? 1 : 2))
            }
        }
    }
}

private struct RecentProjects: View {
    @ObservedObject var model: AppModel
    @Binding var presented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近工程").fontWeight(.semibold)
            if AppFiles.recents.isEmpty { Text("打开或保存的工程会出现在这里。").foregroundStyle(Theme.muted) }
            ForEach(AppFiles.recents, id: \.path) { url in
                Button {
                    presented = false
                    model.openProject(url)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(url.lastPathComponent).lineLimit(1)
                        Text(url.deletingLastPathComponent().lastPathComponent).lineLimit(1)
                            .font(.caption).foregroundStyle(Theme.muted)
                    }.frame(width: 235, alignment: .leading)
                }.buttonStyle(StudioButton(plain: true, height: 40))
            }
        }.padding(15)
    }
}
