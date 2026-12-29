#pragma once
#include <stddef.h>
#include <stdint.h>

// Times are source milliseconds, coordinates are normalized and top-left based.
// Mode 0 uses the Recordly envelope, mode 1 uses the legacy click response.
typedef struct {
    double start_ms, end_ms, speed;
    uint32_t fps, zoom_percent, smoothing, camera_mode, auto_zoom, cursor;
} CameraTrackConfig;

typedef struct {
    double time_ms, x, y;
    uint32_t click;
} TracePointC;

typedef struct {
    double start_ms, end_ms, x, y;
} ManualRegionC;

// Focus is the full-depth anchor. Blend its translation by zoom progress.
// click_age_ms is -1 outside the ripple interval.
typedef struct {
    float scale, focus_x, focus_y, cursor_x, cursor_y;
    uint32_t cursor_visible;
    float cursor_scale, click_x, click_y;
    int32_t click_age_ms;
} CameraFrameC;

int32_t plan_camera_track(const CameraTrackConfig *config,
                         const TracePointC *trace, size_t trace_count,
                         const ManualRegionC *manual, size_t manual_count,
                         CameraFrameC *output, size_t frame_count);
