use crate::params::{FramePlan, ALPHA_MASK};

pub const CLICK_RING_COLOR: u32 = pack_rgb(0xFF, 0xAC, 0x44);
pub const CURSOR_FILL_COLOR: u32 = pack_rgb(0xFF, 0xFF, 0xFF);
pub const CURSOR_BORDER_COLOR: u32 = pack_rgb(0x18, 0x23, 0x35);

#[inline]
pub const fn pack_rgb(r: u8, g: u8, b: u8) -> u32 {
    (r as u32) | ((g as u32) << 8) | ((b as u32) << 16) | ALPHA_MASK
}

/// Projects an input pixel coordinate `q` into output frame space using exact signed floor.
#[inline]
pub fn project_coord(q: u32, origin: u32, inner: u32, crop: u32, pad: u32) -> i64 {
    let num = (i64::from(q) - i64::from(origin)) * i64::from(inner);
    i64::from(pad) + num.div_euclid(i64::from(crop))
}

/// Draws the click ring (if active) and pointer cursor (on top), clipped to the full output frame.
pub fn draw_overlays(dst: &mut [u32], plan: &FramePlan) {
    if !plan.show_pointer {
        return;
    }

    let w = plan.w as usize;
    let h = plan.h as usize;

    if let Some(age) = plan.click_age {
        if age < 400 {
            let cx = project_coord(
                plan.focus_x,
                plan.origin_x,
                plan.inner_w,
                plan.crop_w,
                plan.pad,
            );
            let cy = project_coord(
                plan.focus_y,
                plan.origin_y,
                plan.inner_h,
                plan.crop_h,
                plan.pad,
            );
            let radius = 10 + i64::from(age / 16);
            draw_click_ring(dst, w, h, cx, cy, radius);
        }
    }

    let cur_cx = project_coord(
        plan.smooth_x_q8 >> 8,
        plan.origin_x,
        plan.inner_w,
        plan.crop_w,
        plan.pad,
    );
    let cur_cy = project_coord(
        plan.smooth_y_q8 >> 8,
        plan.origin_y,
        plan.inner_h,
        plan.crop_h,
        plan.pad,
    );
    draw_cursor(dst, w, h, cur_cx, cur_cy);
}

fn draw_click_ring(dst: &mut [u32], w: usize, h: usize, cx: i64, cy: i64, radius: i64) {
    let inner_r2 = (radius - 2) * (radius - 2);
    let outer_r2 = radius * radius;

    let y_min = (cy - radius).max(0);
    let y_max = (cy + radius).min(h as i64 - 1);
    let x_min = (cx - radius).max(0);
    let x_max = (cx + radius).min(w as i64 - 1);
    if y_min > y_max || x_min > x_max {
        return;
    }

    for y in y_min..=y_max {
        let dy = y - cy;
        let dy2 = dy * dy;
        if dy2 > outer_r2 {
            continue;
        }
        let row = &mut dst[y as usize * w..(y as usize + 1) * w];
        for x in x_min..=x_max {
            let dx = x - cx;
            let d2 = dx * dx + dy2;
            if d2 >= inner_r2 && d2 <= outer_r2 {
                row[x as usize] = CLICK_RING_COLOR;
            }
        }
    }
}

fn draw_cursor(dst: &mut [u32], w: usize, h: usize, cx: i64, cy: i64) {
    const RADIUS: i64 = 8;
    const INNER_R2: i64 = 36;
    const OUTER_R2: i64 = 64;

    let y_min = (cy - RADIUS).max(0);
    let y_max = (cy + RADIUS).min(h as i64 - 1);
    let x_min = (cx - RADIUS).max(0);
    let x_max = (cx + RADIUS).min(w as i64 - 1);
    if y_min > y_max || x_min > x_max {
        return;
    }

    for y in y_min..=y_max {
        let dy = y - cy;
        let dy2 = dy * dy;
        if dy2 > OUTER_R2 {
            continue;
        }
        let row = &mut dst[y as usize * w..(y as usize + 1) * w];
        for x in x_min..=x_max {
            let dx = x - cx;
            let d2 = dx * dx + dy2;
            if d2 <= INNER_R2 {
                row[x as usize] = CURSOR_FILL_COLOR;
            } else if d2 <= OUTER_R2 {
                row[x as usize] = CURSOR_BORDER_COLOR;
            }
        }
    }
}
