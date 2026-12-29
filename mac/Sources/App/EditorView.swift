import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            previewColumn
            Rectangle().fill(Theme.line).frame(width: 1)
            inspector
                .frame(width: 340)
        }
        .background(Theme.ink)
        .foregroundStyle(Theme.text)
    }

    private var previewColumn: some View {
        VStack(spacing: 0) {
            toolbar
            ZStack {
                Theme.ink
                if let img = model.previewImage {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(18)
                        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                } else if model.previewBusy {
                    ProgressView("正在渲染预览…")
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "photo").font(.system(size: 28)).foregroundStyle(Theme.muted)
                        Text(model.previewError ?? "调整参数后会在这里显示所选引擎的单帧预览")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 360)
                    }
                }
                if model.previewBusy && model.previewImage != nil {
                    VStack {
                        HStack {
                            Spacer()
                            ProgressView().controlSize(.small).padding(10)
                        }
                        Spacer()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let err = model.previewError, model.previewImage != nil {
                Text(err).font(.system(size: 11)).foregroundStyle(Theme.bad).lineLimit(2).padding(.horizontal, 16)
            }
            transport
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                model.leaveEditor(for: .welcome)
            } label: { Image(systemName: "square.grid.2x2") }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
            Text(model.projectURL?.deletingPathExtension().lastPathComponent ?? model.project?.inputURL.deletingPathExtension().lastPathComponent ?? "未命名")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            if model.dirty {
                Text("未保存").font(.system(size: 11)).foregroundStyle(Theme.orange)
            }
            Spacer()
            Picker("引擎", selection: $model.engine) {
                ForEach(RenderEngine.allCases) { e in Text(e.displayName).tag(e) }
            }
            .pickerStyle(.segmented)
            .frame(width: 240)
            .onChange(of: model.engine) { _, _ in
                model.rebuildMotion()
                model.schedulePreview(delay: 0.05)
            }
            Button {
                model.schedulePreview(delay: 0)
            } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain).foregroundStyle(Theme.blue)
            DuoButton(title: "导出", systemImage: "square.and.arrow.up", prominent: true) { model.beginExport() }
                .frame(width: 92)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.panel)
    }

    private var transport: some View {
        VStack(spacing: 8) {
            if let p = model.project {
                TimelineBar(
                    start: p.start,
                    end: model.clipEnd,
                    playhead: model.playhead,
                    duration: max(model.sourceDuration, model.clipEnd),
                    manual: p.manual,
                    captions: p.captions,
                    onSeek: { model.setPlayhead($0) }
                )
                .padding(.horizontal, 14)
                HStack {
                    Button { model.togglePlay() } label: {
                        Image(systemName: model.playing ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.plain)
                    Text(TimeFormat.clock(model.playhead))
                        .font(.system(size: 12, design: .monospaced))
                    Text("/ \(TimeFormat.clock(model.clipEnd))")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    if model.sourceSize.width > 0 {
                        Text("\(Int(model.sourceSize.width))×\(Int(model.sourceSize.height)) · \(String(format: "%.0f", model.sourceFPS)) fps")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.muted)
                    }
                    Text(model.trace.isEmpty ? "无轨迹" : "\(model.trace.count) 个采样")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 14)
            }
        }
        .padding(.vertical, 10)
        .background(Theme.panel)
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let binding = projectBinding {
                    clipSection(binding)
                    lookSection(binding)
                    cursorSection(binding)
                    manualSection(binding)
                    captionSection(binding)
                    mediaSection(binding)
                }
            }
            .padding(14)
        }
        .background(Theme.panel.opacity(0.65))
    }

    private var projectBinding: Binding<StudioProject>? {
        guard model.project != nil else { return nil }
        return Binding(
            get: { model.project ?? StudioProject(inputURL: URL(fileURLWithPath: "/")) },
            set: { model.project = $0; model.markDirty() }
        )
    }

    private func clipSection(_ p: Binding<StudioProject>) -> some View {
        PanelCard(title: "裁切与速度") {
            labeledSlider("开始", value: p.start, range: 0...max(0.01, model.sourceDuration), format: TimeFormat.clock)
            labeledSlider("结束（0 为片尾）", value: p.end, range: 0...max(0.01, model.sourceDuration), format: { $0 <= 0 ? "片尾" : TimeFormat.clock($0) })
            labeledSlider("速度", value: p.speed, range: 0.25...4, format: { String(format: "%.2f×", $0) })
            Stepper(value: p.fps, in: 1...60) { Text("帧率 \(p.wrappedValue.fps) fps").font(.system(size: 13)) }
            Picker("宽度", selection: p.width) {
                Text("原始宽度").tag(0)
                let widths = [640, 960, 1280, 1920, 2560, 3840]
                ForEach(widths, id: \.self) { width in
                    Text("\(width) px").tag(width)
                }
                let current = p.wrappedValue.width
                if current > 0 && !widths.contains(current) {
                    Text("\(current) px").tag(current)
                }
            }
            .pickerStyle(.menu)
        }
    }

    private func lookSection(_ p: Binding<StudioProject>) -> some View {
        PanelCard(title: "画面") {
            Stepper(value: p.zoom, in: 100...400) { Text("缩放 \(p.wrappedValue.zoom)%").font(.system(size: 13)) }
            Stepper(value: p.padding, in: 0...400) { Text("留白 \(p.wrappedValue.padding) px").font(.system(size: 13)) }
            Stepper(value: p.radius, in: 0...400) { Text("圆角 \(p.wrappedValue.radius) px").font(.system(size: 13)) }
            colorRow("上色", hex: p.top)
            colorRow("下色", hex: p.bottom)
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [Theme.color(p.wrappedValue.top), Theme.color(p.wrappedValue.bottom)], startPoint: .top, endPoint: .bottom))
                .frame(height: 28)
                .overlay(RoundedRectangle(cornerRadius: CGFloat(min(14, p.wrappedValue.radius))).stroke(Color.white.opacity(0.4), lineWidth: 2).padding(4))
        }
    }

    private func cursorSection(_ p: Binding<StudioProject>) -> some View {
        PanelCard(title: "光标") {
            Toggle("绘制光标", isOn: p.cursor)
            Toggle("点击自动缩放", isOn: p.autoZoom)
            if model.engine == .metal {
                Picker("运镜", selection: p.cameraMode) {
                    ForEach(CameraMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .disabled(!p.wrappedValue.autoZoom)
            } else {
                Text("当前引擎使用经典点击放大。")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Toggle("保留音轨", isOn: p.audio)
            Stepper(value: p.smoothing, in: 0...95) { Text("平滑 \(p.wrappedValue.smoothing)").font(.system(size: 13)) }
            HStack {
                Text(model.project?.traceURL?.lastPathComponent ?? "未附加轨迹").font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
                Button("选择") { pickTrace(p) }.buttonStyle(.plain).foregroundStyle(Theme.blue)
                if p.wrappedValue.traceURL != nil {
                    Button("移除") { p.wrappedValue.traceURL = nil }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private func manualSection(_ p: Binding<StudioProject>) -> some View {
        PanelCard(title: "手动焦点") {
            Text("手动区间内镜头锁定到指定位置，并隐藏光标。时间使用原片秒数。")
                .font(.system(size: 11)).foregroundStyle(Theme.muted)
            ForEach(p.wrappedValue.manual) { item in
                manualRow(p, item: item)
            }
            DuoButton(title: "在播放头添加", systemImage: "plus") {
                let t = model.playhead
                p.wrappedValue.manual.append(ManualFocus(start: t, end: min(model.clipEnd, t + 1.5), x: 0.5, y: 0.5))
            }
        }
    }

    private func manualRow(_ p: Binding<StudioProject>, item: ManualFocus) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(TimeFormat.clock(item.start)) – \(TimeFormat.clock(item.end))")
                    .font(.system(size: 12, design: .monospaced))
                Spacer()
                Button { p.wrappedValue.manual.removeAll { $0.id == item.id } } label: {
                    Image(systemName: "trash").font(.system(size: 11))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
            if let i = p.wrappedValue.manual.firstIndex(where: { $0.id == item.id }) {
                HStack {
                    Text("起").frame(width: 16).font(.system(size: 11)).foregroundStyle(Theme.muted)
                    TextField("开始", value: p.manual[i].start, format: .number.precision(.fractionLength(2)))
                        .textFieldStyle(.roundedBorder)
                    Text("止")
                    TextField("结束", value: p.manual[i].end, format: .number.precision(.fractionLength(2)))
                        .textFieldStyle(.roundedBorder)
                }
                HStack {
                    Text("X \(String(format: "%.2f", p.wrappedValue.manual[i].x))").font(.system(size: 11, design: .monospaced)).frame(width: 58, alignment: .leading)
                    Slider(value: p.manual[i].x, in: 0...1)
                }
                HStack {
                    Text("Y \(String(format: "%.2f", p.wrappedValue.manual[i].y))").font(.system(size: 11, design: .monospaced)).frame(width: 58, alignment: .leading)
                    Slider(value: p.manual[i].y, in: 0...1)
                }
                Button("用当前预览位置") { model.setPlayhead(p.wrappedValue.manual[i].start) }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.blue)
            }
        }
        .padding(8)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func captionSection(_ p: Binding<StudioProject>) -> some View {
        PanelCard(title: "字幕") {
            ForEach(p.captions) { item in
                if let i = p.wrappedValue.captions.firstIndex(where: { $0.id == item.id }) {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("字幕", text: p.captions[i].text).textFieldStyle(.roundedBorder)
                        HStack {
                            TextField("开始", value: p.captions[i].start, format: .number.precision(.fractionLength(2)))
                                .textFieldStyle(.roundedBorder)
                            TextField("结束", value: p.captions[i].end, format: .number.precision(.fractionLength(2)))
                                .textFieldStyle(.roundedBorder)
                            Button { p.wrappedValue.captions.removeAll { $0.id == item.id } } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
            DuoButton(title: "添加字幕", systemImage: "captions.bubble") {
                let t = model.playhead
                p.wrappedValue.captions.append(Caption(start: t, end: min(model.clipEnd, t + 2), text: ""))
            }
        }
    }

    private func mediaSection(_ p: Binding<StudioProject>) -> some View {
        PanelCard(title: "素材") {
            fileRow("视频", name: p.wrappedValue.inputURL.lastPathComponent) { pickInput(p) }
            fileRow("摄像头", name: p.wrappedValue.webcamURL?.lastPathComponent ?? "无") { pickWebcam(p) }
            if p.wrappedValue.webcamURL != nil {
                Button("移除摄像头画中画") { p.wrappedValue.webcamURL = nil }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Text(p.wrappedValue.inputURL.path)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.muted)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    private func fileRow(_ title: String, name: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 48, alignment: .leading)
            Text(name).font(.system(size: 12)).lineLimit(1)
            Spacer()
            Button("更换", action: action).buttonStyle(.plain).foregroundStyle(Theme.blue).font(.system(size: 12))
        }
    }

    private func labeledSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 12)).foregroundStyle(Theme.muted)
                Spacer()
                Text(format(value.wrappedValue)).font(.system(size: 12, design: .monospaced))
            }
            Slider(value: value, in: range)
        }
    }

    private func colorRow(_ title: String, hex: Binding<String>) -> some View {
        HStack {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 36, alignment: .leading)
            Circle().fill(Theme.color(hex.wrappedValue)).frame(width: 14, height: 14)
                .overlay(Circle().stroke(Color.white.opacity(0.3)))
            TextField("#RRGGBB", text: hex)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .onSubmit { hex.wrappedValue = StudioProject.normalizedColor(hex.wrappedValue) ?? hex.wrappedValue }
        }
    }

    private func pickTrace(_ p: Binding<StudioProject>) {
        guard let url = model.chooseFile(title: "选择轨迹 CSV", types: [.commaSeparatedText, .plainText, .data]) else { return }
        p.wrappedValue.traceURL = url
        model.reloadAssets()
    }

    private func pickInput(_ p: Binding<StudioProject>) {
        guard let url = model.chooseFile(title: "更换源视频", types: [.movie, .mpeg4Movie, .quickTimeMovie]) else { return }
        p.wrappedValue.inputURL = url
        model.reloadAssets()
    }

    private func pickWebcam(_ p: Binding<StudioProject>) {
        guard let url = model.chooseFile(title: "选择摄像头视频", types: [.movie, .mpeg4Movie, .quickTimeMovie]) else { return }
        p.wrappedValue.webcamURL = url
    }
}

struct TimelineBar: View {
    var start: Double
    var end: Double
    var playhead: Double
    var duration: Double
    var manual: [ManualFocus]
    var captions: [Caption]
    var onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                if duration > 0 {
                    Capsule()
                        .fill(Theme.blue.opacity(0.35))
                        .frame(width: max(2, span(start, end, w)))
                        .offset(x: x(start, w))
                    ForEach(manual) { m in
                        Capsule().fill(Theme.orange.opacity(0.85))
                            .frame(width: max(2, span(m.start, m.end, w)), height: 6)
                            .offset(x: x(m.start, w))
                    }
                    ForEach(captions) { c in
                        Capsule().fill(Color.white.opacity(0.7))
                            .frame(width: max(2, span(c.start, c.end, w)), height: 3)
                            .offset(x: x(c.start, w), y: 7)
                    }
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2, height: 18)
                        .offset(x: x(playhead, w) - 1)
                }
            }
            .frame(height: 18)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                guard duration > 0, w > 0 else { return }
                onSeek(min(max(0, v.location.x / w), 1) * duration)
            })
        }
        .frame(height: 22)
    }

    private func x(_ t: Double, _ w: CGFloat) -> CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(t, 0), duration) / duration) * w
    }

    private func span(_ a: Double, _ b: Double, _ w: CGFloat) -> CGFloat {
        max(0, x(b, w) - x(a, w))
    }
}
