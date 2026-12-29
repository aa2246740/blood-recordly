import AppKit
import SwiftUI

struct ExportSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var issues: [String] {
        model.toolchain.issues(for: model.engine, format: model.outputFormat)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("导出").font(.system(size: 18, weight: .semibold))
            Text("导出成功后才会替换同名文件。")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
            Picker("引擎", selection: $model.engine) {
                ForEach(RenderEngine.allCases) { e in
                    Text("\(e.displayName) · \(e.detail)").tag(e)
                }
            }
            .pickerStyle(.radioGroup)
            .disabled(isRunning)
            Picker("格式", selection: $model.outputFormat) {
                ForEach(OutputFormat.allCases) { f in Text(f.displayName).tag(f) }
            }
            .pickerStyle(.segmented)
            .disabled(isRunning)
            if model.outputFormat == .mp4 && model.engine == .metal {
                #if DUOJING_HAS_X264
                VStack(alignment: .leading, spacing: 4) {
                    Picker("编码方式", selection: $model.encoderProfile) {
                        ForEach(EncoderProfile.allCases, id: \.self) { profile in
                            Text(profile.title).tag(profile)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(isRunning)
                    Text("极速多核最快；均衡压缩体积减半且支持边下边播；省电硬件功耗最低。")
                        .font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
                #else
                Text("当前版本使用低功耗硬件编码。")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                #endif
            }
            if model.outputFormat == .gif && model.engine == .metal {
                Text("GIF 使用 Rust 引擎和经典点击放大。")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            if model.project?.webcamURL != nil {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle("去掉画中画背景（ANE）", isOn: $model.cutout)
                        .disabled(isRunning)
                    Text("仅在导出时生效。适合真人视频，卡通头像可能会消失。")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            if !issues.isEmpty {
                Text(issues.joined(separator: "\n"))
                    .font(.system(size: 12)).foregroundStyle(Theme.bad)
            }
            log
            HStack {
                if isRunning {
                    Button("取消") { model.cancelExport() }
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isRunning ? "导出中…" : "选择位置并导出") { pickAndExport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isRunning || !issues.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(Theme.ink)
        .foregroundStyle(Theme.text)
    }

    private var isRunning: Bool {
        if case .running = model.exportPhase { return true }
        return false
    }

    @ViewBuilder
    private var log: some View {
        switch model.exportPhase {
        case .idle:
            EmptyView()
        case .running:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView().controlSize(.small)
                logText
            }
        case .done(let url):
            VStack(alignment: .leading, spacing: 6) {
                Label("已写入 \(url.lastPathComponent)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.good)
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(.plain).foregroundStyle(Theme.blue)
                logText
            }
        case .failed(let msg):
            VStack(alignment: .leading, spacing: 6) {
                Text(msg).foregroundStyle(Theme.bad).font(.system(size: 12))
                logText
            }
        }
    }

    private var logText: some View {
        ScrollView {
            Text(model.exportLog.suffix(12).joined(separator: "\n"))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: model.exportLog.isEmpty ? 0 : 90)
    }

    private func pickAndExport() {
        let panel = NSSavePanel()
        let ext = model.outputFormat == .gif ? "gif" : "mp4"
        panel.allowedContentTypes = model.outputFormat == .gif ? [.gif] : [.mpeg4Movie]
        panel.canCreateDirectories = true
        let base = model.projectURL?.deletingPathExtension().lastPathComponent
            ?? model.project?.inputURL.deletingPathExtension().lastPathComponent
            ?? "双镜导出"
        panel.nameFieldStringValue = "\(base)-\(model.engine.rawValue).\(ext)"
        panel.title = "导出成片"
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.pathExtension.lowercased() != ext {
            url = url.appendingPathExtension(ext)
        }
        model.export(to: url)
    }
}
