import Foundation

/// Swift imports the C layout from CameraTrack.h. Keep all buffers alive for
/// the synchronous call. Rust owns no Swift memory after the call returns.
enum CameraTrack {
    static func plan(project: StudioProject, trace: [TraceSample], end: Double,
                     count: Int) throws -> [CameraFrameC] {
        var config = CameraTrackConfig(
            start_ms: project.start * 1000, end_ms: end * 1000,
            speed: project.speed, fps: UInt32(project.fps), zoom_percent: UInt32(project.zoom),
            smoothing: UInt32(project.smoothing), camera_mode: project.cameraMode == .classic ? 1 : 0,
            auto_zoom: project.autoZoom ? 1 : 0, cursor: project.cursor ? 1 : 0)
        let samples = trace.map { sample in
            TracePointC(time_ms: Double(sample.timeMs), x: sample.x, y: sample.y,
                        click: sample.click ? 1 : 0)
        }
        let regions = project.manual.map { span in
            ManualRegionC(start_ms: span.start * 1000, end_ms: span.end * 1000,
                          x: span.x, y: span.y)
        }
        var frames = [CameraFrameC](repeating: CameraFrameC(), count: count)
        guard plan_camera_track(&config, samples, samples.count, regions, regions.count,
                                &frames, count) == 1 else {
            throw ProjectError.invalid("无法计算镜头轨迹，请检查剪辑时间、帧率和鼠标轨迹。")
        }
        return frames
    }
}
