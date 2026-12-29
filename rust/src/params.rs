pub const PARAMS_LEN: usize = 12;
pub const STATE_LEN: usize = 8;

pub const MIN_DIM: u32 = 16;
pub const MAX_DIM: u32 = 8192;
pub const MAX_TIME_MS: u32 = 86_400_000;
pub const MAX_FLAGS: u32 = 15;
pub const MIN_ZOOM: u32 = 100;
pub const MAX_ZOOM: u32 = 400;
pub const MAX_SMOOTHING: u32 = 95;

pub const FLAG_SHOW_POINTER: u32 = 1;
pub const FLAG_CLICK: u32 = 2;
pub const FLAG_AUTO_ZOOM: u32 = 4;
pub const FLAG_MANUAL_ZOOM: u32 = 8;

pub const ALPHA_MASK: u32 = 0xFF00_0000;

/// Validated geometry, colors, overlay inputs, and next clip state for one frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FramePlan {
    pub w: u32,
    pub h: u32,
    pub pad: u32,
    pub radius: u32,
    pub inner_w: u32,
    pub inner_h: u32,
    pub crop_w: u32,
    pub crop_h: u32,
    pub origin_x: u32,
    pub origin_y: u32,
    pub bg_top: u32,
    pub bg_bottom: u32,
    pub show_pointer: bool,
    pub click_age: Option<u32>,
    pub focus_x: u32,
    pub focus_y: u32,
    pub smooth_x_q8: u32,
    pub smooth_y_q8: u32,
    pub next_state: [u32; STATE_LEN],
}

/// Validates all parameters, clip state, and buffer lengths without mutating any caller memory.
pub fn validate_and_plan(
    params: &[u32],
    state: &[u32],
    src_n: usize,
    dst_n: usize,
) -> Option<FramePlan> {
    if params.len() != PARAMS_LEN || state.len() != STATE_LEN {
        return None;
    }

    let w = params[0];
    let h = params[1];
    if !(MIN_DIM..=MAX_DIM).contains(&w) || !(MIN_DIM..=MAX_DIM).contains(&h) {
        return None;
    }

    let expected_pixels = (w as usize) * (h as usize);
    if src_n != expected_pixels || dst_n != expected_pixels {
        return None;
    }

    let time_ms = params[2];
    let pointer_x = params[3];
    let pointer_y = params[4];
    let flags = params[5];
    let zoom_percent = params[6];
    let padding_px = params[7];
    let radius_px = params[8];
    let bg_top = params[9];
    let bg_bottom = params[10];
    let smoothing_percent = params[11];

    let max_inset = w.min(h) / 4;
    if time_ms > MAX_TIME_MS
        || pointer_x >= w
        || pointer_y >= h
        || flags > MAX_FLAGS
        || !(MIN_ZOOM..=MAX_ZOOM).contains(&zoom_percent)
        || padding_px > max_inset
        || radius_px > max_inset
        || smoothing_percent > MAX_SMOOTHING
    {
        return None;
    }

    let initialized = state[0];
    let prev_t = state[1];
    let old_smooth_x = state[2];
    let old_smooth_y = state[3];
    let old_clicked = state[4];
    let old_click_time = state[5];
    let old_focus_x = state[6];
    let old_focus_y = state[7];

    if initialized > 1 || old_clicked > 1 {
        return None;
    }
    if initialized == 0
        && (prev_t != 0
            || old_smooth_x != 0
            || old_smooth_y != 0
            || old_clicked != 0
            || old_click_time != 0
            || old_focus_x != 0
            || old_focus_y != 0)
    {
        return None;
    }

    let max_smooth_x = (w - 1) * 256;
    let max_smooth_y = (h - 1) * 256;
    if prev_t > time_ms
        || old_smooth_x > max_smooth_x
        || old_smooth_y > max_smooth_y
        || old_click_time > prev_t
        || old_focus_x >= w
        || old_focus_y >= h
    {
        return None;
    }

    let (smooth_x_q8, smooth_y_q8) = if initialized == 0 {
        (pointer_x * 256, pointer_y * 256)
    } else {
        let s = u64::from(smoothing_percent);
        let inv_s = 100 - s;
        let sx = (u64::from(old_smooth_x) * s + u64::from(pointer_x) * 256 * inv_s + 50) / 100;
        let sy = (u64::from(old_smooth_y) * s + u64::from(pointer_y) * 256 * inv_s + 50) / 100;
        (sx as u32, sy as u32)
    };

    let (clicked, click_time, focus_x, focus_y) = if (flags & FLAG_CLICK) != 0 {
        (1u32, time_ms, pointer_x, pointer_y)
    } else {
        (old_clicked, old_click_time, old_focus_x, old_focus_y)
    };

    let (zoom, zoom_focus_x, zoom_focus_y) = if (flags & FLAG_MANUAL_ZOOM) != 0 {
        (zoom_percent, pointer_x, pointer_y)
    } else if (flags & FLAG_AUTO_ZOOM) != 0 && clicked == 1 {
        let age = time_ms - click_time;
        let tail = 1750u32.saturating_sub(age);
        let a = u64::from(age.min(250).min(tail));
        let delta = u64::from(zoom_percent - 100) * a * a * (750 - 2 * a) / 15_625_000;
        (100 + delta as u32, focus_x, focus_y)
    } else {
        (100u32, 0u32, 0u32)
    };

    let crop_w = (w * 100) / zoom;
    let crop_h = (h * 100) / zoom;
    let origin_x = (i64::from(zoom_focus_x) - i64::from(crop_w / 2))
        .clamp(0, i64::from(w - crop_w)) as u32;
    let origin_y = (i64::from(zoom_focus_y) - i64::from(crop_h / 2))
        .clamp(0, i64::from(h - crop_h)) as u32;
    let inner_w = w - 2 * padding_px;
    let inner_h = h - 2 * padding_px;

    let next_state = [
        1,
        time_ms,
        smooth_x_q8,
        smooth_y_q8,
        clicked,
        click_time,
        focus_x,
        focus_y,
    ];

    Some(FramePlan {
        w,
        h,
        pad: padding_px,
        radius: radius_px,
        inner_w,
        inner_h,
        crop_w,
        crop_h,
        origin_x,
        origin_y,
        bg_top,
        bg_bottom,
        show_pointer: (flags & FLAG_SHOW_POINTER) != 0,
        click_age: if clicked == 1 {
            Some(time_ms - click_time)
        } else {
            None
        },
        focus_x,
        focus_y,
        smooth_x_q8,
        smooth_y_q8,
        next_state,
    })
}
