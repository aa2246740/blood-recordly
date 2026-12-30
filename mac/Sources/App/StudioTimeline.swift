import SwiftUI

struct StudioTimeline: View {
    @ObservedObject var model: AppModel
    let project: StudioProject
    @ViewState private var zoom = 1.0
    @ViewState private var scroll = ScrollPosition(edge: .leading)

    var body: some View {
        VStack(spacing: 0) {
            tools
            Theme.divider
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Color.clear.frame(width: 1, height: 25)
                    lane(L.t("视频", "Video"), "film", Theme.ice, 46)
                    lane(L.t("放大", "Zoom"), "plus.magnifyingglass", Theme.violet, 32)
                    lane(L.t("字幕", "Captions"), "captions.bubble", Theme.mint, 32)
                }
                .frame(width: 86)
                GeometryReader { proxy in
                    let width = max(1, (proxy.size.width - 26) * zoom)
                    let scale = width / max(0.01, model.sourceDuration)
                    ScrollView(.horizontal) {
                        ZStack(alignment: .topLeading) {
                            VStack(spacing: 6) {
                                TimeRuler(duration: model.sourceDuration, scale: scale).frame(height: 25)
                                    .contentShape(Rectangle()).gesture(scrub(scale))
                                strip(width: width, scale: scale)
                                laneBlocks(captions: false, scale: scale)
                                laneBlocks(captions: true, scale: scale)
                            }
                            .frame(width: width)
                            Playhead(playback: model.playback, scale: scale, viewport: proxy.size.width,
                                     scroll: $scroll)
                        }
                        .coordinateSpace(name: "tracks")
                        .padding(.leading, 8).padding(.trailing, 18)
                    }
                    .scrollPosition($scroll)
                    .onChange(of: zoom) { _, _ in
                        scroll.scrollTo(x: max(0, model.playback.position * scale - proxy.size.width / 2))
                    }
                }
            }
            .frame(height: 153).padding(.bottom, 14)
        }
        .background(Theme.panel)
    }

    private var tools: some View {
        HStack(spacing: 6) {
            SymbolButton(icon: "arrow.uturn.backward", title: L.t("撤销  ⌘Z", "Undo  ⌘Z"), action: model.undo)
                .disabled(model.undoStack.isEmpty)
            SymbolButton(icon: "arrow.uturn.forward", title: L.t("重做  ⇧⌘Z", "Redo  ⇧⌘Z"), action: model.redo)
                .disabled(model.redoStack.isEmpty)
            Theme.separator.frame(height: 17).padding(.horizontal, 5)
            Button { model.addBlock(caption: false) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").foregroundStyle(Theme.violet)
                    Text(L.t("加放大", "Zoom"))
                    Text("Z").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.muted)
                }
            }
            Button { model.addBlock(caption: true) } label: {
                Label(L.t("加字幕", "Caption"), systemImage: "plus")
            }
            if model.selection != nil {
                SymbolButton(icon: "trash", title: L.t("删除所选片段", "Delete Selected"), action: model.removeSelection)
            }
            Spacer(minLength: 6)
            SymbolButton(icon: "minus.magnifyingglass", title: L.t("缩小时间线", "Zoom Out")) { zoom = max(1, zoom / 1.5) }
            StudioSlider(value: $zoom, range: 1...8, color: Theme.muted).frame(width: 86)
            SymbolButton(icon: "plus.magnifyingglass", title: L.t("放大时间线", "Zoom In")) { zoom = min(8, zoom * 1.5) }
        }
        .buttonStyle(StudioButton(height: 27, radius: 6))
        .padding(.horizontal, 12).frame(height: 44)
    }

    private func lane(_ label: String, _ icon: String, _ color: Color, _ height: Double) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 15)
            Text(label)
        }.font(.system(size: 12, weight: .medium)).frame(height: height)
    }

    private func scrub(_ scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("tracks")).onChanged { value in
            if NSApp.keyWindow?.firstResponder is NSTextView {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
            model.playback.seek(value.location.x / scale)
        }
    }

    private func strip(width: Double, scale: Double) -> some View {
        let left = project.start * scale
        let right = model.clipEnd * scale
        return ZStack(alignment: .leading) {
            FilmstripView(url: project.inputURL, duration: model.sourceDuration, width: width)
                .frame(width: width, height: 46).clipped().contentShape(Rectangle()).gesture(scrub(scale))
            Group {
                Color.black.opacity(0.72).frame(width: max(0, left))
                Color.black.opacity(0.72).frame(width: max(0, width - right)).offset(x: right)
                RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.ice, lineWidth: 1.5)
                    .frame(width: max(0, right - left)).offset(x: left)
            }.allowsHitTesting(false)
            trim(left: true, scale: scale).offset(x: left)
            trim(left: false, scale: scale).offset(x: right - 12)
        }
        .frame(width: width, height: 46, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func trim(left: Bool, scale: Double) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(Theme.ice)
            .frame(width: 12, height: 46)
            .overlay(Capsule().fill(Theme.ink.opacity(0.7)).frame(width: 2, height: 16))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("tracks")).onChanged { value in
                model.beginEdit()
                let time = value.location.x / scale
                if left {
                    let start = max(0, min(time, model.clipEnd - 0.1))
                    model.edit { $0.start = start }
                    model.playback.seek(start)
                } else {
                    let end = min(model.sourceDuration, max(project.start + 0.1, time))
                    model.edit { $0.end = end >= model.sourceDuration ? 0 : end }
                    model.playback.seek(end - 1 / model.sourceFPS)
                }
            }.onEnded { _ in model.endEdit() })
            .help(left ? L.t("拖动裁切开头", "Drag to trim start") : L.t("拖动裁切结尾", "Drag to trim end"))
    }

    private func laneBlocks(captions: Bool, scale: Double) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.038))
                .contentShape(Rectangle()).gesture(scrub(scale))
            if captions {
                ForEach(project.captions) { item in
                    block(item.id, item.start, item.end, text: item.text, scale: scale, caption: true)
                }
            } else {
                ForEach(model.plan.automatic, id: \.lowerBound) { span in
                    let width = (span.upperBound - span.lowerBound) * scale
                    RoundedRectangle(cornerRadius: 6).fill(Theme.violet.opacity(0.2))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.violet.opacity(0.3)))
                        .overlay {
                            if width > 68 {
                                Label(width > 125
                                      ? L.fmt("自动  %.2f×", "Auto  %.2f×", Double(project.zoom) / 100)
                                      : L.t("自动", "Auto"),
                                      systemImage: "wand.and.stars")
                                    .foregroundStyle(Theme.violet).font(.system(size: 11, weight: .medium))
                            }
                        }
                        .frame(width: max(1, width))
                        .gesture(scrub(scale)).onTapGesture { model.tab = .motion; model.selection = nil }
                        .offset(x: span.lowerBound * scale)
                }
                ForEach(project.manual) { item in
                    block(item.id, item.start, item.end, text: L.t("手动放大", "Manual Zoom"), scale: scale, caption: false)
                }
            }
        }
        .frame(height: 32)
        .clipped()
    }

    private func block(_ id: UUID, _ start: Double, _ end: Double, text: String, scale: Double, caption: Bool) -> some View {
        TimelineBlock(model: model, id: id, start: start, end: end, text: text, scale: scale, caption: caption)
            .frame(width: max(3, (end - start) * scale - 1), height: 32)
            .offset(x: start * scale).zIndex(model.selection == id ? 2 : 1)
    }
}

private struct TimeRuler: View {
    let duration: Double
    let scale: Double

    var body: some View {
        Canvas { context, size in
            let interval = [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600, 7200, 14400]
                .first { $0 * scale >= 62 } ?? 21600
            for index in 0...max(0, Int(duration * 5 / interval)) {
                let seconds = Double(index) * interval / 5
                let x = seconds * scale
                let main = index.isMultiple(of: 5)
                context.fill(Path(CGRect(x: x, y: main ? 17 : 21, width: 1, height: main ? 8 : 4)),
                             with: .color(.white.opacity(main ? 0.42 : 0.2)))
                if main, x < size.width - 30 {
                    let clock = interval < 1 ? TimeFormat.clock(seconds) : String(TimeFormat.clock(seconds).dropLast(3))
                    let label = Text(clock).font(.system(size: 10, design: .monospaced)).foregroundColor(Theme.muted)
                    context.draw(label, at: CGPoint(x: x, y: 10), anchor: .leading)
                }
            }
        }
    }
}

private struct Playhead: View {
    @ObservedObject var playback: Playback
    let scale: Double
    let viewport: CGFloat
    @Binding var scroll: ScrollPosition

    var body: some View {
        let x = playback.position * scale
        VStack(spacing: 0) {
            Image(systemName: "bookmark.fill").resizable().frame(width: 12, height: 14)
                .frame(width: 16, height: 24, alignment: .top).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("tracks"))
                    .onChanged { playback.seek($0.location.x / scale) })
            Rectangle().frame(width: 1.5, height: 138).offset(y: -10).allowsHitTesting(false)
        }
        .foregroundStyle(Theme.orange).shadow(color: Theme.orange.opacity(0.45), radius: 3)
        .frame(width: 16, height: 152, alignment: .top)
        .offset(x: x - 8)
        .onChange(of: Int(x / max(1, viewport - 26))) { _, _ in
            if playback.playing { scroll.scrollTo(x: max(0, x - 12)) }
        }
    }
}

private struct FilmstripView: View {
    let url: URL
    let duration: Double
    let width: Double
    @ViewState private var frames: [CGImage] = []

    var body: some View {
        let count = max(2, min(128, Int(ceil(width / 76))))
        HStack(spacing: 0) {
            ForEach(frames.indices, id: \.self) { index in
                Image(decorative: frames[index], scale: 1).resizable().scaledToFill()
                    .frame(width: width / Double(frames.count), height: 46).clipped()
            }
        }
        .task(id: "\(url.path)-\(count)-\(duration)") {
            guard duration > 0 else { return }
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            let images = await Filmstrip.images(url, duration: duration, count: count)
            if !Task.isCancelled { frames = images }
        }
    }
}

private struct TimelineBlock: View {
    @ObservedObject var model: AppModel
    let id: UUID
    let start: Double
    let end: Double
    let text: String
    let scale: Double
    let caption: Bool
    @ViewState private var original: Range<Double>?
    private enum DragMode { case left, move, right }
    @ViewState private var mode = DragMode.move

    var body: some View {
        let selected = model.selection == id
        let color = caption ? Theme.mint : Theme.violet
        GeometryReader { proxy in
            let width = proxy.size.width
            HStack(spacing: 4) {
                if width > 24 { handle }
                Spacer(minLength: 0)
                if width > 64 {
                    if !caption, width > 105 { Image(systemName: "scope") }
                    Text(text).lineLimit(1)
                }
                Spacer(minLength: 0)
                if width > 24 { handle }
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, min(6, width / 6))
            .foregroundStyle(color)
            .frame(width: width, height: 32)
            .background(color.opacity(selected ? 0.32 : caption ? 0.15 : 0.24), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? .white : color.opacity(0.38), lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("tracks"))
                .onChanged { drag in
                    if original == nil {
                        original = start..<end
                        let local = drag.startLocation.x - start * scale
                        let edge = min(11, width / 4)
                        mode = local < edge ? .left : local > width - edge ? .right : .move
                        model.selection = id
                        model.tab = caption ? .captions : .motion
                        model.beginEdit()
                        model.playback.seek(min(end - 0.001, max(start, drag.startLocation.x / scale)))
                    }
                    if let original, abs(drag.translation.width) > 1 { move(original, by: drag.translation.width / scale) }
                }
                .onEnded { _ in original = nil; model.endEdit() })
        }
        .help(L.t("拖动移动位置，拖动两端改时长", "Drag to move, drag edges to resize"))
    }

    private var handle: some View {
        Capsule().fill(.white.opacity(0.48)).frame(width: 2, height: 12)
    }

    private func move(_ range: Range<Double>, by delta: Double) {
        var lower = range.lowerBound
        var upper = range.upperBound
        switch mode {
        case .left: lower = max(0, min(lower + delta, upper - 0.1))
        case .right: upper = min(model.sourceDuration, max(upper + delta, lower + 0.1))
        case .move:
            let shift = max(-lower, min(delta, model.sourceDuration - upper))
            lower += shift
            upper += shift
        }
        model.edit { project in
            if caption, let index = project.captions.firstIndex(where: { $0.id == id }) {
                project.captions[index].start = lower
                project.captions[index].end = upper
            } else if let index = project.manual.firstIndex(where: { $0.id == id }) {
                project.manual[index].start = lower
                project.manual[index].end = upper
            }
        }
        model.playback.seek(mode == .right ? upper - 0.02 : lower)
    }
}
