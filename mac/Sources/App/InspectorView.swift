import SwiftUI
import UniformTypeIdentifiers

private struct Backdrop: Identifiable {
    let id: String
    let top: String
    let bottom: String

    init(_ title: String, _ top: String, _ bottom: String) {
        id = title
        self.top = top
        self.bottom = bottom
    }

    static let presets = [
        Backdrop("午夜蓝", "#3B4EC2", "#14132B"), Backdrop("日落余晖", "#FFAF75", "#DC354A"),
        Backdrop("冰川蓝", "#8AE4FD", "#2C57DF"), Backdrop("极光紫", "#D9A2FF", "#5120B1"),
        Backdrop("薄荷青", "#73E8CA", "#0D495C"), Backdrop("蜜桃粉", "#FFD5AA", "#E777A2"),
        Backdrop("深海", "#4657BA", "#181531"), Backdrop("熔岩", "#FF6627", "#420F23"),
        Backdrop("钛银", "#F3F7FF", "#8D99B0"), Backdrop("蓝莓", "#77CFFF", "#754BCC"),
        Backdrop("曜石", "#464B58", "#0A0B10"), Backdrop("纯黑", "#000000", "#000000")
    ]
}

struct InspectorView: View {
    @ObservedObject var model: AppModel
    let project: StudioProject

    var body: some View {
        VStack(spacing: 0) {
            Segments(value: $model.tab, choices: [(.appearance, "外观", "paintpalette"),
                (.motion, "运镜", "scope"), (.captions, "字幕与机位", "captions.bubble")], height: 32)
                .padding(.horizontal, 14).padding(.vertical, 15)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch model.tab {
                    case .appearance: appearance
                    case .motion: motion
                    case .captions: captions
                    }
                }
                .padding(.horizontal, 19).padding(.top, 4).padding(.bottom, 22)
            }
            .id(model.tab)
        }
        .font(.system(size: 13))
        .toggleStyle(.switch).controlSize(.small)
        .tint(Theme.orange)
    }

    private func switchRow(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: value).labelsHidden()
        }
    }

    private func heading(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon).font(.system(size: 14, weight: .semibold))
    }

    private func slider(_ title: String, _ key: WritableKeyPath<StudioProject, Int>, max: Double,
                        min: Double = 0, suffix: String = " px") -> some View {
        let value = project[keyPath: key]
        let binding = Binding<Double>(get: { Double(value) }, set: { newValue in
            model.edit { $0[keyPath: key] = Int(newValue.rounded()) }
        })
        return VStack(spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text(key == \.zoom ? String(format: "%.2f×", Double(value) / 100) : "\(value)\(suffix)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .frame(minWidth: 52).padding(.horizontal, 4).frame(height: 22)
                    .background(Theme.control, in: RoundedRectangle(cornerRadius: 5))
            }
            StudioSlider(value: binding, range: min...max) { active in
                if active { model.beginEdit() } else { model.endEdit() }
            }.accessibilityLabel(title)
        }
    }

    @ViewBuilder private var appearance: some View {
        HStack {
            heading("画布背景", icon: "photo.on.rectangle")
            Spacer()
            Button {
                if let url = model.chooseFile(title: "选择背景图片", types: [.png, .jpeg, .heic]) {
                    model.edit { $0.wallpaperURL = url }
                }
            } label: { Label("选图片", systemImage: "plus") }.buttonStyle(StudioButton(plain: true, height: 22))
                .foregroundStyle(Theme.muted)
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 4), spacing: 9) {
            ForEach(Backdrop.presets) { preset in swatch(preset) }
        }
        HStack(spacing: 10) {
            colorWell("顶部", \.top)
            colorWell("底部", \.bottom)
        }
        Theme.divider
        VStack(spacing: 13) {
            slider("留白边距", \.padding, max: max(100, min(400, project.canvasSize(source: model.sourceSize).height / 4)))
            slider("画面圆角", \.radius, max: 90)
            slider("画布阴影", \.shadow, max: 100, suffix: "%")
        }
        Theme.divider
        heading("画面比例", icon: "aspectratio")
        Segments(value: Binding(get: { project.canvasAspect }, set: { aspect in
            let preset = project.presetWidths(source: model.sourceSize).firstIndex(of: project.width)
            model.edit {
                $0.canvasAspect = aspect
                if let preset { $0.width = $0.presetWidths(source: model.sourceSize)[preset] }
            }
        }), choices: [
            (0, "原比例", ""), (16.0 / 9, "16:9", ""), (9.0 / 16, "9:16", ""), (1, "1:1", "")])
        HStack {
            Text("分辨率")
            Spacer()
            ResolutionMenu(model: model, project: project)
        }
    }

    private func swatch(_ preset: Backdrop) -> some View {
        let selected = project.top == preset.top && project.bottom == preset.bottom && project.wallpaperURL == nil
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            model.edit {
                $0.top = preset.top
                $0.bottom = preset.bottom
                $0.wallpaperURL = nil
            }
        } label: {
            shape.fill(LinearGradient(colors: [Theme.color(preset.top), Theme.color(preset.bottom)],
                                      startPoint: .top, endPoint: .bottom))
                .frame(height: 43)
                .overlay(shape.strokeBorder(Theme.line))
                .overlay {
                    if selected {
                        shape.inset(by: -2).stroke(Theme.orange, lineWidth: 2)
                        Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).shadow(radius: 2)
                    }
                }
        }.buttonStyle(.plain).help(preset.id).accessibilityLabel(preset.id)
    }

    private func colorWell(_ title: String, _ key: WritableKeyPath<StudioProject, String>) -> some View {
        let selection = Binding<Color>(get: { Theme.color(project[keyPath: key]) }, set: { value in
            guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
            model.edit {
                $0[keyPath: key] = StudioProject.hex(r: Int((rgb.redComponent * 255).rounded()),
                    g: Int((rgb.greenComponent * 255).rounded()), b: Int((rgb.blueComponent * 255).rounded()))
                $0.wallpaperURL = nil
            }
        })
        return HStack(spacing: 5) {
            ColorPicker(title, selection: selection, supportsOpacity: false).labelsHidden().fixedSize()
            Text(project[keyPath: key]).font(.system(size: 11, design: .monospaced))
            Spacer(minLength: 0)
            Text(title).font(.system(size: 10)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 7).frame(height: 33).background(Theme.control, in: RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder private var motion: some View {
        heading("镜头跟随", icon: "viewfinder")
        switchRow("点击自动放大", model.binding(\.autoZoom, in: project))
        Segments(value: model.binding(\.cameraMode, in: project),
                 choices: [(.recordly, "连续跟镜", "move.3d"), (.classic, "经典放大", "plus.magnifyingglass")])
        slider("缩放倍率", \.zoom, max: 300, min: 120)
        slider("跟镜平滑度", \.smoothing, max: 95, suffix: "%")
        Theme.divider
        heading("鼠标轨迹", icon: "cursorarrow.motionlines")
        switchRow("显示鼠标与点击波纹", model.binding(\.cursor, in: project))
        HStack {
            if let url = project.traceURL {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.muted)
                Spacer()
                SymbolButton(icon: "xmark", title: "移除轨迹") { model.edit { $0.traceURL = nil } }
            }
            Button(project.traceURL == nil ? "导入鼠标轨迹…" : "更换") {
                if let url = model.chooseFile(title: "选择鼠标轨迹", types: [.commaSeparatedText]) {
                    model.edit { $0.traceURL = url }
                }
            }.buttonStyle(StudioButton(height: 27))
        }
        Theme.divider
        HStack {
            heading("手动放大", icon: "scope")
            Spacer()
            SymbolButton(icon: "plus", title: "添加放大") { model.addBlock(caption: false) }
        }
        if let focus = model.focus {
            timing(focus.id, start: focus.start, end: focus.end, caption: false)
            Label("点击左侧画面设置焦点", systemImage: "cursorarrow.click").foregroundStyle(Theme.peach)
            Button("删除这段放大", action: model.removeSelection).buttonStyle(StudioButton())
        } else {
            Text("按 Z 添加放大片段，再点画面选焦点。拖动片段两端可以调整时长。")
                .font(.system(size: 12)).lineSpacing(4).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(project.manual) { item in
                Button {
                    model.selection = item.id
                    model.playback.seek(item.start)
                } label: {
                    Label("\(TimeFormat.clock(item.start))  –  \(TimeFormat.clock(item.end))", systemImage: "scope")
                        .monospacedDigit()
                }.buttonStyle(StudioButton())
            }
        }
    }

    @ViewBuilder private var captions: some View {
        HStack {
            heading("字幕", icon: "captions.bubble")
            Spacer()
            Button("添加字幕") { model.addBlock(caption: true) }.buttonStyle(StudioButton(height: 27))
        }
        VStack(spacing: 6) {
            ForEach(project.captions.sorted { $0.start < $1.start }) { item in
                Button {
                    model.selection = item.id
                    model.playback.seek(item.start)
                } label: {
                    HStack {
                        Text(TimeFormat.clock(item.start)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.mint)
                        Text(item.text).lineLimit(1)
                        Spacer()
                    }
                    .padding(9)
                    .background(model.selection == item.id ? Theme.mint.opacity(0.13) : Theme.control, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain)
            }
        }
        if let item = model.caption {
            TextField("输入字幕", text: Binding(get: { item.text }, set: { text in
                model.edit {
                    if let index = $0.captions.firstIndex(where: { $0.id == item.id }) { $0.captions[index].text = text }
                }
            }), axis: .vertical)
            .lineLimit(2...5).textFieldStyle(.plain).padding(10)
            .background(Theme.ink, in: RoundedRectangle(cornerRadius: 8))
            timing(item.id, start: item.start, end: item.end, caption: true)
            Button("删除字幕", action: model.removeSelection).buttonStyle(StudioButton())
        }
        Theme.divider
        HStack {
            heading("画中画", icon: "pip")
            Spacer()
            if project.webcamURL != nil {
                Toggle("显示画中画", isOn: model.binding(\.webcamEnabled, in: project)).labelsHidden()
            }
        }
        HStack {
            Button(project.webcamURL == nil ? "添加摄像头视频…" : "更换视频") {
                if let url = model.chooseFile(title: "选择画中画视频", types: [.movie]) {
                    model.edit { $0.webcamURL = url; $0.webcamEnabled = true }
                }
            }.buttonStyle(StudioButton())
            if let url = project.webcamURL {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.muted)
                Spacer()
                SymbolButton(icon: "xmark", title: "移除画中画") { model.edit { $0.webcamURL = nil } }
            }
        }
        switchRow("真人抠像（ANE）", $model.cutout).disabled(project.activeWebcam == nil)
        Text("导出时去掉真人视频的背景。动画头像请保持关闭。")
            .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }

    private func timing(_ id: UUID, start: Double, end: Double, caption: Bool) -> some View {
        HStack(spacing: 10) {
            ForEach([true, false], id: \.self) { left in
                let binding = Binding<Double>(get: { left ? start : end }, set: { value in
                    let lower = left ? max(0, min(value, end - 0.05)) : start
                    let upper = left ? end : max(lower + 0.05, min(value, model.sourceDuration))
                    model.edit { project in
                        if caption, let index = project.captions.firstIndex(where: { $0.id == id }) {
                            project.captions[index].start = lower
                            project.captions[index].end = upper
                        } else if let index = project.manual.firstIndex(where: { $0.id == id }) {
                            project.manual[index].start = lower
                            project.manual[index].end = upper
                        }
                    }
                    model.playback.seek(lower)
                })
                HStack {
                    Text(left ? "起点" : "终点").foregroundStyle(Theme.muted)
                    TextField("", value: binding, format: .number.precision(.fractionLength(2)))
                        .textFieldStyle(.plain).monospacedDigit().multilineTextAlignment(.trailing)
                    Text("秒").foregroundStyle(Theme.muted)
                }.padding(8).background(Theme.control, in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }
}

struct ResolutionMenu: View {
    @ObservedObject var model: AppModel
    let project: StudioProject

    var body: some View {
        let canvas = project.canvasSize(source: model.sourceSize)
        Menu {
            let widths = project.presetWidths(source: model.sourceSize)
            ForEach(widths, id: \.self) { width in
                Button(width == 0 ? "原分辨率" : width == widths[1] ? "1080p" : "4K") {
                    model.edit { $0.width = width }
                }
            }
        } label: {
            Text(verbatim: "\(Int(canvas.width)) × \(Int(canvas.height))").monospacedDigit()
        }.fixedSize()
    }
}
