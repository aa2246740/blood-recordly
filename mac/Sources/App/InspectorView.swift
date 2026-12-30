import SwiftUI
import UniformTypeIdentifiers

private struct Backdrop: Identifiable {
    let id: String
    let en: String
    let top: String
    let bottom: String

    init(_ zh: String, _ en: String, _ top: String, _ bottom: String) {
        self.id = zh
        self.en = en
        self.top = top
        self.bottom = bottom
    }

    var title: String { L.t(id, en) }

    static let presets = [
        Backdrop("午夜蓝", "Midnight", "#3B4EC2", "#14132B"), Backdrop("日落余晖", "Sunset", "#FFAF75", "#DC354A"),
        Backdrop("冰川蓝", "Glacier", "#8AE4FD", "#2C57DF"), Backdrop("极光紫", "Aurora", "#D9A2FF", "#5120B1"),
        Backdrop("薄荷青", "Mint", "#73E8CA", "#0D495C"), Backdrop("蜜桃粉", "Peach", "#FFD5AA", "#E777A2"),
        Backdrop("深海", "Deep Sea", "#4657BA", "#181531"), Backdrop("熔岩", "Lava", "#FF6627", "#420F23"),
        Backdrop("钛银", "Titanium", "#F3F7FF", "#8D99B0"), Backdrop("蓝莓", "Berry", "#77CFFF", "#754BCC"),
        Backdrop("曜石", "Obsidian", "#464B58", "#0A0B10"), Backdrop("纯黑", "Black", "#000000", "#000000")
    ]
}

struct InspectorView: View {
    @ObservedObject var model: AppModel
    let project: StudioProject

    var body: some View {
        VStack(spacing: 0) {
            Segments(value: $model.tab, choices: [
                (.appearance, L.t("外观", "Style"), "paintpalette"),
                (.motion, L.t("运镜", "Zoom"), "scope"),
                (.captions, L.t("字幕与机位", "Captions"), "captions.bubble")
            ], height: 32)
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
            heading(L.t("背景", "Background"), icon: "photo.on.rectangle")
            Spacer()
            Button {
                if let url = model.chooseFile(title: L.t("选择背景图", "Choose Wallpaper"), types: [.png, .jpeg, .heic]) {
                    model.edit { $0.wallpaperURL = url }
                }
            } label: { Label(L.t("选图", "Image"), systemImage: "plus") }.buttonStyle(StudioButton(plain: true, height: 22))
                .foregroundStyle(Theme.muted)
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 4), spacing: 9) {
            ForEach(Backdrop.presets) { preset in swatch(preset) }
        }
        HStack(spacing: 10) {
            colorWell(L.t("顶部", "Top"), \.top)
            colorWell(L.t("底部", "Bottom"), \.bottom)
        }
        Theme.divider
        VStack(spacing: 13) {
            slider(L.t("边距", "Padding"), \.padding, max: max(100, min(400, project.canvasSize(source: model.sourceSize).height / 4)))
            slider(L.t("圆角", "Corners"), \.radius, max: 90)
            slider(L.t("阴影", "Shadow"), \.shadow, max: 100, suffix: "%")
        }
        Theme.divider
        heading(L.t("比例", "Aspect Ratio"), icon: "aspectratio")
        Segments(value: Binding(get: { project.canvasAspect }, set: { aspect in
            let preset = project.presetWidths(source: model.sourceSize).firstIndex(of: project.width)
            model.edit {
                $0.canvasAspect = aspect
                if let preset { $0.width = $0.presetWidths(source: model.sourceSize)[preset] }
            }
        }), choices: [
            (0, L.t("原比例", "Original"), ""), (16.0 / 9, "16:9", ""), (9.0 / 16, "9:16", ""), (1, "1:1", "")])
        HStack {
            Text(L.t("分辨率", "Resolution"))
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
        }.buttonStyle(.plain).help(preset.title).accessibilityLabel(preset.title)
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
        return HStack(spacing: 4) {
            ColorPicker(title, selection: selection, supportsOpacity: false).labelsHidden().fixedSize()
            Text(project[keyPath: key]).font(.system(size: 10.5, design: .monospaced)).lineLimit(1).fixedSize()
            Spacer(minLength: 2)
            Text(title).font(.system(size: 10)).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 6).frame(height: 33).background(Theme.control, in: RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder private var motion: some View {
        heading(L.t("自动跟镜", "Auto-Zoom"), icon: "viewfinder")
        switchRow(L.t("点击自动放大", "Zoom on Click"), model.binding(\.autoZoom, in: project))
        Segments(value: model.binding(\.cameraMode, in: project),
                 choices: [(.recordly, L.t("连续跟镜", "Smooth Follow"), "move.3d"),
                           (.classic, L.t("经典放大", "Classic"), "plus.magnifyingglass")])
        slider(L.t("放大倍率", "Zoom Scale"), \.zoom, max: 300, min: 120)
        slider(L.t("跟镜平滑度", "Smoothness"), \.smoothing, max: 95, suffix: "%")
        Theme.divider
        heading(L.t("鼠标光标", "Cursor"), icon: "cursorarrow.motionlines")
        switchRow(L.t("显示光标与点击波纹", "Show Cursor & Clicks"), model.binding(\.cursor, in: project))
        HStack {
            if let url = project.traceURL {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.muted)
                Spacer()
                SymbolButton(icon: "xmark", title: L.t("移除轨迹", "Remove Trace")) { model.edit { $0.traceURL = nil } }
            }
            Button(project.traceURL == nil ? L.t("导入鼠标轨迹…", "Import Trace…") : L.t("更换", "Replace")) {
                if let url = model.chooseFile(title: L.t("选择鼠标轨迹", "Choose Cursor Trace"), types: [.commaSeparatedText]) {
                    model.edit { $0.traceURL = url }
                }
            }.buttonStyle(StudioButton(height: 27))
        }
        Theme.divider
        HStack {
            heading(L.t("手动放大", "Manual Zoom"), icon: "scope")
            Spacer()
            SymbolButton(icon: "plus", title: L.t("添加放大", "Add Zoom")) { model.addBlock(caption: false) }
        }
        if let focus = model.focus {
            timing(focus.id, start: focus.start, end: focus.end, caption: false)
            Label(L.t("点击左侧画面选焦点", "Click canvas to set focus"), systemImage: "cursorarrow.click").foregroundStyle(Theme.peach)
            Button(L.t("删除放大", "Delete Zoom"), action: model.removeSelection).buttonStyle(StudioButton())
        } else {
            Text(L.t(
                "按 Z 添加放大片段，再点画面定焦点。拖动片段两端可改时长。",
                "Press Z to add a zoom block, then click the canvas to set focus. Drag edges to resize."
            ))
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
            heading(L.t("字幕", "Captions"), icon: "captions.bubble")
            Spacer()
            Button(L.t("添加", "Add")) { model.addBlock(caption: true) }.buttonStyle(StudioButton(height: 27))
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
            TextField(L.t("输入字幕…", "Enter caption…"), text: Binding(get: { item.text }, set: { text in
                model.edit {
                    if let index = $0.captions.firstIndex(where: { $0.id == item.id }) { $0.captions[index].text = text }
                }
            }), axis: .vertical)
            .lineLimit(2...5).textFieldStyle(.plain).padding(10)
            .background(Theme.ink, in: RoundedRectangle(cornerRadius: 8))
            timing(item.id, start: item.start, end: item.end, caption: true)
            Button(L.t("删除字幕", "Delete Caption"), action: model.removeSelection).buttonStyle(StudioButton())
        }
        Theme.divider
        HStack {
            heading(L.t("画中画", "Webcam PiP"), icon: "pip")
            Spacer()
            if project.webcamURL != nil {
                Toggle(L.t("显示画中画", "Show Webcam"), isOn: model.binding(\.webcamEnabled, in: project)).labelsHidden()
            }
        }
        HStack {
            Button(project.webcamURL == nil ? L.t("添加视频…", "Add Video…") : L.t("更换", "Replace")) {
                if let url = model.chooseFile(title: L.t("选择画中画视频", "Choose Webcam Video"), types: [.movie]) {
                    model.edit { $0.webcamURL = url; $0.webcamEnabled = true }
                }
            }.buttonStyle(StudioButton())
            if let url = project.webcamURL {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.muted)
                Spacer()
                SymbolButton(icon: "xmark", title: L.t("移除画中画", "Remove Webcam")) { model.edit { $0.webcamURL = nil } }
            }
        }
        switchRow(L.t("真人抠像（ANE）", "Person Cutout (ANE)"), $model.cutout).disabled(project.activeWebcam == nil)
        Text(L.t(
            "导出时去除真人背景，卡通头像请保持关闭。",
            "Removes background on export via Neural Engine. Keep off for avatars."
        ))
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
                    Text(left ? L.t("起点", "Start") : L.t("终点", "End")).foregroundStyle(Theme.muted)
                    TextField("", value: binding, format: .number.precision(.fractionLength(2)))
                        .textFieldStyle(.plain).monospacedDigit().multilineTextAlignment(.trailing)
                    Text(L.t("秒", "s")).foregroundStyle(Theme.muted)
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
                Button(width == 0 ? L.t("原分辨率", "Original") : width == widths[1] ? "1080p" : "4K") {
                    model.edit { $0.width = width }
                }
            }
        } label: {
            Text(verbatim: "\(Int(canvas.width)) × \(Int(canvas.height))").monospacedDigit()
        }.fixedSize()
    }
}
