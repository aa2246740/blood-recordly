import SwiftUI

struct WelcomeView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 14) {
                    LensMark()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("双镜").font(.system(size: 34, weight: .bold, design: .rounded))
                        Text("同一段录屏，Blood 与 Rust 两套运镜").font(.system(size: 14)).foregroundStyle(Theme.muted)
                    }
                }
                Text("录下屏幕、系统声音和光标轨迹，或者打开已有视频。调整裁切、速度、缩放、手动焦点和字幕，再用所选引擎导出 MP4 或 GIF。")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    DuoButton(title: "开始录制", systemImage: "record.circle", prominent: true, tint: Theme.orange) {
                        model.leaveEditor(for: .record)
                    }
                    DuoButton(title: "打开视频", systemImage: "film") { model.chooseVideo() }
                    DuoButton(title: "打开工程", systemImage: "folder") { model.chooseProject() }
                }
                toolchainCard
                Spacer(minLength: 0)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Rectangle().fill(Theme.line).frame(width: 1)

            VStack(alignment: .leading, spacing: 12) {
                Text("最近工程").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                let recents = AppFiles.recents
                if recents.isEmpty {
                    Text("还没有保存过工程。录制或打开视频后，保存为 .duojing 即可出现在这里。")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                } else {
                    ForEach(recents, id: \.path) { url in
                        Button {
                            model.openProject(url)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "doc.text").foregroundStyle(Theme.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(url.deletingPathExtension().lastPathComponent)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(Theme.text)
                                    Text(url.deletingLastPathComponent().path)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.muted)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                            }
                            .padding(10)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
            }
            .padding(22)
            .frame(width: 320, alignment: .topLeading)
            .background(Theme.panel.opacity(0.55))
        }
        .background(Theme.ink)
        .foregroundStyle(Theme.text)
    }

    private var toolchainCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(model.toolchain.isReady ? Theme.good : Theme.orange).frame(width: 8, height: 8)
                Text(model.toolchain.isReady ? "渲染工具链已就绪" : "渲染工具链不完整")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("重新检测") { model.refreshToolchain() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.blue)
            }
            if model.toolchain.problems.isEmpty {
                Text("python3、ffmpeg、studio.py 与两份引擎库都可以找到。")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            } else {
                ForEach(model.toolchain.problems, id: \.self) { item in
                    Text("· \(item)").font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct LensMark: View {
    var body: some View {
        ZStack {
            Circle().stroke(Theme.blue, lineWidth: 4).frame(width: 36, height: 36).offset(x: -8)
            Circle().stroke(Theme.orange, lineWidth: 4).frame(width: 36, height: 36).offset(x: 8)
        }
        .frame(width: 58, height: 44)
    }
}
