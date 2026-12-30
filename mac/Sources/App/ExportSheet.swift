import SwiftUI
import UniformTypeIdentifiers

struct ExportSheet: View {
    @ObservedObject var model: AppModel
    @ViewState private var advanced = false

    private var hardware: Bool { model.outputFormat == .mp4 && model.engine == .metal }
    private var issues: [String] { model.toolchain.issues(for: model.engine, format: model.outputFormat) }
    private var running: Bool { model.exportPhase == .running }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "square.and.arrow.up").foregroundStyle(Theme.peach).font(.system(size: 18))
                Text(L.t("导出视频", "Export Video")).font(.system(size: 19, weight: .semibold))
                Spacer()
                if !running {
                    SymbolButton(icon: "xmark", title: L.t("关闭", "Close")) { model.showExport = false }
                        .keyboardShortcut(.cancelAction)
                }
            }
            if let project = model.project {
                switch model.exportPhase {
                case .running: progress
                case .done(let url): completion(url, project: project)
                case .idle, .failed: configuration(project)
                }
            }
        }
        .font(.system(size: 13))
        .padding(24).frame(width: 536)
        .background(Theme.color("#1A1B20"), in: RoundedRectangle(cornerRadius: 19))
        .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(Color.white.opacity(0.13)))
        .shadow(color: .black.opacity(0.65), radius: 32, y: 18)
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder private func configuration(_ project: StudioProject) -> some View {
        let widths = project.presetWidths(source: model.sourceSize)
        VStack(spacing: 12) {
            row(L.t("格式", "Format")) {
                Segments(value: $model.outputFormat, choices: [(.mp4, "MP4", "film"), (.gif, "GIF", "photo.stack")])
            }
            row(L.t("分辨率", "Resolution")) {
                Segments(value: model.binding(\.width, in: project),
                         choices: [(0, L.t("原分辨率", "Original"), ""), (widths[1], "1080p", ""), (widths[2], "4K", "")])
            }
            row(L.t("帧率", "Frame Rate")) {
                Segments(value: model.binding(\.fps, in: project),
                         choices: [(60, "60 fps", ""), (30, "30 fps", "")])
            }
        }
        Theme.divider
        if hardware {
            #if DUOJING_HAS_X264
            VStack(alignment: .leading, spacing: 10) {
                Text(L.t("编码预设", "Preset")).fontWeight(.semibold)
                preset(.auto, icon: "bolt.fill", detail: L.t("最快出片", "Fastest export"), code: "x264")
                preset(.balanced, icon: "slider.horizontal.3", detail: L.t("体积减约 42% · 支持网页秒开", "~42% smaller · Web faststart"), code: "balanced")
                preset(.vt, icon: "leaf.fill", detail: L.t("功耗约 3.5 W · 适合长视频", "~3.5 W · Great for long videos"), code: "vt")
            }
            #else
            Text(L.t("使用低功耗硬件编码", "Using power-saving hardware encoding")).foregroundStyle(Theme.muted)
            #endif
        } else {
            Text(L.t("兼容导出使用原比例和经典放大，不含壁纸与阴影。",
                     "Compatibility mode uses original aspect ratio and classic zoom without wallpaper or shadow."))
                .foregroundStyle(Theme.muted).font(.system(size: 12))
        }
        DisclosureGroup(L.t("高级选项", "Advanced"), isExpanded: $advanced) {
            let choices: [(RenderEngine, String, String)] = model.outputFormat == .gif
                ? [(.rust, "Rust", ""), (.blood, "Blood", "")]
                : [(.metal, L.t("硬件 Metal", "Hardware Metal"), ""), (.rust, "Rust", ""), (.blood, "Blood", "")]
            Segments(value: Binding(get: { model.outputFormat == .gif && model.engine == .metal ? .rust : model.engine },
                                    set: { model.engine = $0 }), choices: choices)
                .padding(.top, 6)
        }.foregroundStyle(Theme.muted)
        if case let .failed(message) = model.exportPhase {
            Text(message).foregroundStyle(Theme.peach).lineLimit(3).textSelection(.enabled)
        } else if !issues.isEmpty {
            Text(issues.joined(separator: " ")).foregroundStyle(Theme.peach).lineLimit(3)
        }
        Theme.divider
        HStack {
            let size = exportSize(project)
            Text("\(Int(size.width)) × \(Int(size.height))  ·  " + TimeFormat.short(project.outputDuration(sourceDuration: model.sourceDuration)))
                .foregroundStyle(Theme.muted).monospacedDigit()
            Spacer()
            Button(L.t("取消", "Cancel")) { model.showExport = false }.buttonStyle(StudioButton(plain: true))
            Button(L.t("导出…", "Export…"), action: chooseDestination)
                .buttonStyle(StudioButton(highlighted: true, height: 35)).keyboardShortcut(.defaultAction)
                .disabled(!issues.isEmpty)
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title).frame(width: 88, alignment: .leading)
            content()
        }
    }

    private func preset(_ profile: EncoderProfile, icon: String, detail: String, code: String) -> some View {
        let selected = model.encoderProfile == profile
        return Button {
            model.encoderProfile = profile
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 17, weight: .medium))
                    .foregroundStyle(profile == .vt ? Theme.mint : profile == .auto ? Theme.ice : Theme.peach)
                    .frame(width: 34, height: 34).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text(profile.title).fontWeight(.semibold)
                        if profile == .balanced {
                            Text(L.t("推荐", "Best")).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.peach)
                                .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.orange.opacity(0.16), in: Capsule())
                        }
                    }
                    Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Text(code).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.orange : Theme.muted.opacity(0.55)).font(.system(size: 16))
            }
            .padding(.horizontal, 13).frame(height: 62)
            .background(selected ? Theme.orange.opacity(0.08) : Theme.control, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(selected ? Theme.orange : Theme.line))
        }.buttonStyle(.plain)
    }

    private var progress: some View {
        VStack(spacing: 20) {
            HStack {
                Text(L.t("正在导出…", "Exporting…"))
                Spacer()
                TimelineView(.periodic(from: model.exportStarted, by: 0.1)) { context in
                    Text(TimeFormat.clock(context.date.timeIntervalSince(model.exportStarted))).monospacedDigit()
                }
            }
            ProgressView(value: model.progress).tint(Theme.orange).animation(.linear(duration: 0.18), value: model.progress)
            Button(L.t("取消导出", "Cancel"), action: model.cancelExport).buttonStyle(StudioButton())
        }
    }

    private func completion(_ url: URL, project: StudioProject) -> some View {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return VStack(spacing: 15) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.mint).font(.system(size: 36))
            Text(L.t("导出完成", "Export Complete")).font(.system(size: 18, weight: .semibold))
            Text("\(url.lastPathComponent)  ·  \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))  ·  \(TimeFormat.short(project.outputDuration(sourceDuration: model.sourceDuration)))")
                .foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
            HStack {
                Button(L.t("在访达中显示", "Reveal in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(StudioButton())
                Button(L.t("立即播放", "Play Video")) { NSWorkspace.shared.open(url) }.buttonStyle(StudioButton(highlighted: true))
            }
        }.frame(maxWidth: .infinity)
    }

    private func exportSize(_ project: StudioProject) -> CGSize {
        var output = project
        if !hardware { output.canvasAspect = 0 }
        return output.canvasSize(source: model.sourceSize)
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = model.outputFormat == .gif ? [.gif] : [.mpeg4Movie]
        panel.nameFieldStringValue = "\(model.title)\(L.t("-成片", "-export")).\(model.outputFormat.rawValue)"
        panel.title = L.t("导出视频", "Export Video")
        if panel.runModal() == .OK, let url = panel.url { model.export(to: url) }
    }
}
