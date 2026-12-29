/// 主窗口和菜单栏共用的录制状态。
enum RecordingPhase: Equatable {
    case idle
    case preparing
    case countdown(Int)
    case recording
    case finishing
    case failed(String)

    /// 有未完成的录制时，关掉最后一个窗口也要保留菜单栏入口。
    var isActive: Bool {
        switch self {
        case .preparing, .countdown, .recording, .finishing: return true
        case .idle, .failed: return false
        }
    }
}
