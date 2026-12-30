import ScreenCaptureKit
import SwiftUI

struct CaptureStudioView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var catalog: CaptureCatalog
    var initialMode: SourceMode?
    @ViewState private var recent = false
    @ViewState private var sourceList = false

    private var mode: SourceMode { model.capture.mode }
    private var display: CaptureCatalog.DisplayOption? { model.selectedDisplay }
    private var window: CaptureCatalog.WindowOption? { model.selectedWindow }
    private var target: CaptureTarget? { model.captureTarget }
    private var sourceName: String { model.captureSourceName }

    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 20) {
                Text(L.t("选择录制画面", "Choose What to Record")).font(.system(size: 25, weight: .semibold))
                Segments(value: $model.capture.mode, choices: SourceMode.allCases.map { ($0, $0.title, $0.symbol) }, height: 36)
                    .frame(width: 400)
            }
            .padding(.top, 14)
            GeometryReader { proxy in
                sources(available: proxy.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.vertical, 22).padding(.horizontal, 50)
            if mode == .region, display != nil {
                Button(model.capture.region == nil ? L.t("框选录制区域", "Select Area") : L.t("重新框选", "Reselect Area"), action: pickRegion)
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
            if let initialMode { model.capture.mode = initialMode }
            if !catalog.loadedOnce && !model.recorder.isActive { await catalog.reload() }
        }
        .onDisappear { catalog.loadedOnce = false }
        .onChange(of: display?.id) { _, _ in model.capture.region = nil }
        .onChange(of: mode) { _, _ in model.capture.region = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            #if !STUDIO_SHOTS
            if !model.recorder.isActive && catalog.loadedOnce && !catalog.loading {
                Task { await catalog.reload() }
            }
            #endif
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Brand()
            Spacer()
            Button { model.showFloatingLaunchBar() } label: {
                Label(L.t("悬浮条", "Floating Bar"), systemImage: "menubar.dock.rectangle")
            }
            .buttonStyle(StudioButton(plain: true))
            .help(L.t("收起主窗口，切到桌面悬浮条", "Hide main window and use floating bar"))
            SymbolButton(icon: "arrow.clockwise", title: L.t("刷新预览", "Refresh")) { Task { await catalog.reload() } }
            Button { recent.toggle() } label: { Label(L.t("最近打开", "Recent"), systemImage: "clock.arrow.circlepath") }
                .buttonStyle(StudioButton(plain: true))
                .popover(isPresented: $recent, arrowEdge: .bottom) {
                    RecentProjects(model: model, presented: $recent)
                }
            Button(action: model.chooseProject) { Label(L.t("打开项目", "Open Project"), systemImage: "folder") }
                .buttonStyle(StudioButton())
        }
        .padding(.leading, 92).padding(.trailing, 22).frame(height: 58)
    }

    @ViewBuilder private func sources(available: CGSize) -> some View {
        let single = mode == .window ? catalog.windows.count == 1 : catalog.displays.count == 1
        if let message = catalog.errorMessage {
            VStack(spacing: 18) {
                Image(systemName: "display.badge.checkmark").font(.system(size: 44)).foregroundStyle(Theme.ice)
                Text(message).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button(L.t("前往开启", "Open Settings")) {
                        CaptureCatalog.requestScreenCapturePermission()
                        Task { await catalog.reload() }
                    }.buttonStyle(StudioButton(highlighted: true, height: 34))
                    Button(L.t("已开启，刷新", "Refresh")) {
                        Task { await catalog.reload() }
                    }.buttonStyle(StudioButton(height: 34))
                }
            }
        } else if catalog.loading && !catalog.loadedOnce {
            ProgressView()
        } else if (mode == .window ? catalog.windows.isEmpty : catalog.displays.isEmpty) {
            Text(mode == .window ? L.t("没有可录制的桌面窗口", "No recordable windows") : L.t("没有检测到可用显示器", "No displays found"))
                .foregroundStyle(Theme.muted)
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
                    model.capture.windowID = item.id
                }.id("window-\(item.id)")
            }
        } else {
            ForEach(catalog.displays) { item in
                let regionOverlay = (mode == .region && item.id == display?.id) ? model.capture.region : nil
                SourceCard(title: item.shortName,
                           size: item.frame.size, icon: nil, symbol: mode.symbol,
                           selected: item.id == display?.id, large: large,
                           highlightRegion: regionOverlay, filter: {
                    SCContentFilter(display: item.display, excludingApplications: catalog.excluded, exceptingWindows: [])
                }) { model.capture.displayID = item.id }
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
                        Button { model.capture.mode = option; sourceList = false } label: {
                            Label(option.title, systemImage: option.symbol).frame(width: 116, alignment: .leading)
                        }.buttonStyle(StudioButton(plain: true))
                    }
                }.padding(8)
            }
            Theme.separator.frame(height: 25)
            HStack(spacing: 0) {
                audioButton(L.t("麦克风", "Microphone"), enabled: $model.capture.microphone, on: "mic.fill", off: "mic.slash")
                Menu {
                    Button(L.t("系统默认", "System Default")) { model.capture.micDeviceID = nil; model.capture.microphone = true }
                    ForEach(catalog.microphones) { input in
                        Button {
                            model.capture.micDeviceID = input.id
                            model.capture.microphone = true
                        } label: {
                            if input.id == model.capture.micDeviceID { Label(input.name, systemImage: "checkmark") }
                            else { Text(input.name) }
                        }
                    }
                } label: { Image(systemName: "chevron.down").font(.system(size: 10)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L.t("选择麦克风", "Select Microphone"))
            }
            audioButton(L.t("系统声音", "System Audio"), enabled: $model.capture.systemAudio, on: "speaker.wave.2.fill", off: "speaker.slash")
            Theme.separator.frame(height: 25)
            menu(title: model.capture.countdown == 0 ? L.t("无", "Off") : L.t("\(model.capture.countdown) 秒", "\(model.capture.countdown)s"),
                 icon: "timer", selection: $model.capture.countdown,
                 options: [(0, L.t("无倒计时", "No Countdown")), (3, L.t("3 秒", "3 Seconds")), (5, L.t("5 秒", "5 Seconds"))])
            menu(title: "\(model.capture.fps) fps", icon: "film", selection: $model.capture.fps, options: [(60, "60 fps"), (30, "30 fps")])
            Theme.separator.frame(height: 25)
            Button(action: model.chooseVideo) { Label(L.t("导入视频", "Import"), systemImage: "square.and.arrow.down") }
                .buttonStyle(StudioButton(plain: true))
            Button(action: model.openDemo) { Label(L.t("试用示例", "Demo"), systemImage: "play.rectangle") }
                .buttonStyle(StudioButton(plain: true))
            Button(action: start) {
                HStack(spacing: 8) {
                    Circle().fill(.white).frame(width: 12, height: 12)
                    Text(L.t("开始录制", "Record")).font(.system(size: 14, weight: .semibold))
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
            .help(L.t((enabled.wrappedValue ? "关闭" : "开启") + title, (enabled.wrappedValue ? "Mute " : "Enable ") + title))
            .accessibilityLabel(title)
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
        model.pickRegion(returnToFloatingBar: false)
    }

    private func start() {
        model.startCurrentCapture(fromFloatingBar: false)
    }
}

struct SourceCard: View {
    let title: String
    let size: CGSize
    let icon: NSImage?
    let symbol: String
    let selected: Bool
    let large: Bool
    var compact = false
    var highlightRegion: CGRect? = nil
    let filter: () -> SCContentFilter
    let action: () -> Void
    @ViewState private var thumbnail: CGImage?
    @ViewState private var unavailable = false

    var body: some View {
        let innerRadius: CGFloat = compact ? 9 : 11
        let outerRadius: CGFloat = compact ? 12 : 15
        Button(action: action) {
            VStack(spacing: compact ? 7 : 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: innerRadius).fill(Theme.panel)
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .overlay {
                                if let region = highlightRegion, size.width > 0, size.height > 0 {
                                    GeometryReader { geo in
                                        let rx = max(0, min(1, region.minX / size.width)) * geo.size.width
                                        let ry = max(0, min(1, region.minY / size.height)) * geo.size.height
                                        let rw = max(4, min(geo.size.width - rx, region.width / size.width * geo.size.width))
                                        let rh = max(4, min(geo.size.height - ry, region.height / size.height * geo.size.height))
                                        ZStack(alignment: .topLeading) {
                                            Rectangle().fill(.black.opacity(0.35))
                                            Rectangle()
                                                .fill(Theme.orange.opacity(0.14))
                                                .overlay(
                                                    Rectangle().strokeBorder(Theme.orange, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                                                )
                                                .frame(width: rw, height: rh)
                                                .offset(x: rx, y: ry)
                                        }
                                    }
                                }
                            }
                    } else if unavailable {
                        Label(L.t("预览暂不可用", "Preview unavailable"), systemImage: symbol)
                            .font(.system(size: compact ? 11.5 : 13))
                            .foregroundStyle(Theme.muted)
                    } else { ProgressView().controlSize(.small) }
                }
                .aspectRatio(1.7, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: innerRadius))
                .padding(compact ? 3 : 4)
                .overlay(RoundedRectangle(cornerRadius: outerRadius).strokeBorder(selected ? Theme.orange : Theme.line, lineWidth: selected ? 2 : 1))
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: compact ? 18 : 22))
                            .foregroundStyle(.white, Theme.orange)
                            .shadow(radius: 4)
                            .padding(compact ? 10 : 14)
                    }
                }
                HStack(spacing: 6) {
                    if let icon { Image(nsImage: icon).resizable().frame(width: compact ? 15 : 18, height: compact ? 15 : 18) }
                    else { Image(systemName: symbol).font(.system(size: compact ? 11.5 : 13)).foregroundStyle(Theme.ice) }
                    Text(title).font(.system(size: compact ? 12 : 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text("\(Int(size.width)) × \(Int(size.height))")
                        .font(.system(size: compact ? 10 : 11, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                }.padding(.horizontal, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: large) {
            let config = SCStreamConfiguration()
            let maxSide = compact ? (large ? 960 : 540) : (large ? 1500 : 750)
            let dimensions = CaptureGeometry.pixelSize(points: size, scale: 2, maxLongSide: maxSide)
            config.width = dimensions.0
            config.height = dimensions.1
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let source = filter()
            while !Task.isCancelled {
                if let image = try? await SCScreenshotManager.captureImage(contentFilter: source, configuration: config) {
                    thumbnail = image
                    unavailable = false
                } else { unavailable = true }
                try? await Task.sleep(for: .seconds(large ? 1.2 : 2.2))
            }
        }
    }
}

private struct RecentProjects: View {
    @ObservedObject var model: AppModel
    @Binding var presented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.t("最近打开", "Recent Projects")).fontWeight(.semibold)
            if AppFiles.recents.isEmpty {
                Text(L.t("打开或保存的项目会显示在这里。", "Projects you open or save appear here.")).foregroundStyle(Theme.muted)
            }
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
