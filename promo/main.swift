import Foundation

func run() throws {
    let args = CommandLine.arguments
    guard args.count > 2 else { throw StudioError("请使用 promo/render.sh") }
    if args[1] == "audio" {
        try AudioSynth().write(to: URL(fileURLWithPath:args[2]))
        return
    }
    guard args.count >= 5, args[1] == "frames", args[3] == "--lang",
          let language = Language(rawValue: args[4])
    else { throw StudioError("请指定 --lang zh 或 --lang en") }
    let gpu = try Renderer()
    let selected = args.dropFirst(5).compactMap { Int($0) }
    let frames = selected.isEmpty ? Array(0..<Cut.count) : Array(Set(selected)).sorted()
    let film = try Film(gpu.canvas,media:URL(fileURLWithPath:args[2]), frames:frames, language:language)
    let start = ProcessInfo.processInfo.systemUptime
    for i in frames {
        try autoreleasepool {
            let look = try film.draw(frame:i)
            let pixels = try gpu.composite(look)
            try FileHandle.standardOutput.write(contentsOf:pixels)
        }
        if selected.isEmpty && (i+1).isMultiple(of:300) { logStudio("已完成 \(i+1) / \(frames.count) 帧") }
    }
    let elapsed = ProcessInfo.processInfo.systemUptime-start
    logStudio(String(format:"共 %d 帧，渲染与管道写入用时 %.2f 秒",frames.count,elapsed))
}
do { try run() }
catch {
    logStudio(error.localizedDescription)
    exit(1)
}
