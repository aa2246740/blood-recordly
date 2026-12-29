use std::mem::MaybeUninit;
use std::slice;

use crate::params::{FramePlan, ALPHA_MASK, MAX_DIM};

/// Exact vertical gradient color for row `y` of an `h`-tall output frame.
#[inline]
pub fn bg_color_at_row(bg_top: u32, bg_bottom: u32, y: u32, h: u32) -> u32 {
    let top_rgb = bg_top & 0x00FF_FFFF;
    let bot_rgb = bg_bottom & 0x00FF_FFFF;
    if top_rgb == bot_rgb {
        return top_rgb | ALPHA_MASK;
    }
    let denom = h - 1;
    let inv_y = denom - y;
    let r = ((top_rgb & 0xFF) * inv_y + (bot_rgb & 0xFF) * y) / denom;
    let g = (((top_rgb >> 8) & 0xFF) * inv_y + ((bot_rgb >> 8) & 0xFF) * y) / denom;
    let b = (((top_rgb >> 16) & 0xFF) * inv_y + ((bot_rgb >> 16) & 0xFF) * y) / denom;
    r | (g << 8) | (b << 16) | ALPHA_MASK
}

/// Exact horizontal corner cutout count on inner row `ly` (`0..inner_h`) for corner radius `r`.
///
/// For every `lx` in `0..inner_w`, `dx*dx + dy*dy > r*r` holds iff `lx < inset || lx >= inner_w - inset`.
#[inline]
pub fn corner_inset(ly: u32, inner_h: u32, r: u32) -> u32 {
    if r == 0 {
        return 0;
    }
    let edge_y = ly.min(inner_h - 1 - ly);
    if edge_y >= r {
        0
    } else {
        let dy = r - edge_y;
        let max_dx = (r * r - dy * dy).isqrt();
        r - max_dx
    }
}

/// Horizontal nearest-neighbor sampling mode for inner spans.
enum HorizMode<'a> {
    /// `crop_w == inner_w`: contiguous 1:1 copy from `src_row[origin_x + lx]`.
    Copy1x { origin_x: usize },
    /// `crop_w * 2 == inner_w`: exact 2x pixel duplication from `src_row[origin_x + lx / 2]`.
    Scale2x { origin_x: usize },
    /// `crop_w * 4 == inner_w`: exact 4x pixel duplication from `src_row[origin_x + lx / 4]`.
    Scale4x { origin_x: usize },
    /// General exact LUT storing `origin_x + (lx * crop_w) / inner_w`, all entries `< w`.
    Lut { map: &'a [u16] },
}

/// Populates `buf` with exact source X indices `origin + (lx * crop) / inner` using division-free DDA.
///
/// Precondition: `buf.len() == inner as usize`, `inner > 0`, `crop <= 2 * inner`, `origin + crop <= w`.
fn init_x_map<'a>(
    buf: &'a mut [MaybeUninit<u16>],
    origin: u32,
    crop: u32,
    inner: u32,
) -> &'a [u16] {
    debug_assert_eq!(buf.len(), inner as usize);
    debug_assert!(crop <= 2 * inner);

    let mut sx = origin;
    let mut rem = 0u32;
    if crop < inner {
        for slot in buf.iter_mut() {
            slot.write(sx as u16);
            rem += crop;
            if rem >= inner {
                rem -= inner;
                sx += 1;
            }
        }
    } else {
        for slot in buf.iter_mut() {
            slot.write(sx as u16);
            rem += crop;
            if rem >= inner {
                rem -= inner;
                sx += 1;
                if rem >= inner {
                    rem -= inner;
                    sx += 1;
                }
            }
        }
    }

    // SAFETY: Every slot in `buf` was initialized in the loop above.
    unsafe { slice::from_raw_parts(buf.as_ptr().cast::<u16>(), buf.len()) }
}

/// Composes the background gradient, rounded inner viewport, and nearest-neighbor resampled frame.
pub fn compose_frame(src: &[u32], dst: &mut [u32], plan: &FramePlan) {
    let w = plan.w;
    let h = plan.h;
    let w_usize = w as usize;
    let pad = plan.pad;
    let radius = plan.radius;
    let inner_w = plan.inner_w;
    let inner_h = plan.inner_h;
    let crop_w = plan.crop_w;
    let crop_h = plan.crop_h;

    // Fast path: full-frame 1:1 opaque copy (z == 100, pad == 0, radius == 0).
    if pad == 0 && radius == 0 && crop_w == w && crop_h == h {
        for (d, &s) in dst.iter_mut().zip(src.iter()) {
            *d = s | ALPHA_MASK;
        }
        return;
    }

    // Top padding rows.
    for y in 0..pad {
        let bg = bg_color_at_row(plan.bg_top, plan.bg_bottom, y, h);
        let row_start = y as usize * w_usize;
        dst[row_start..row_start + w_usize].fill(bg);
    }

    // Prepare horizontal resampling mode (stack-allocated LUT avoids per-frame heap allocation).
    let mut x_map_buf = [MaybeUninit::<u16>::uninit(); MAX_DIM as usize];
    let horiz_mode = if crop_w == inner_w {
        HorizMode::Copy1x {
            origin_x: plan.origin_x as usize,
        }
    } else if crop_w * 2 == inner_w {
        HorizMode::Scale2x {
            origin_x: plan.origin_x as usize,
        }
    } else if crop_w * 4 == inner_w {
        HorizMode::Scale4x {
            origin_x: plan.origin_x as usize,
        }
    } else {
        let map = init_x_map(
            &mut x_map_buf[..inner_w as usize],
            plan.origin_x,
            crop_w,
            inner_w,
        );
        // Verify upper bound once so inner row gathers need no per-pixel bounds checks.
        debug_assert!(map.last().map_or(true, |&last| (last as usize) < w_usize));
        assert!((plan.origin_x + crop_w) as usize <= w_usize);
        HorizMode::Lut { map }
    };

    // Inner rows with division-free exact vertical DDA and L1-hot row reuse when `sy` repeats.
    let pad_usize = pad as usize;
    let mut sy = plan.origin_y;
    let mut y_rem = 0u32;
    let mut prev_sy = u32::MAX;
    let mut prev_row_start = 0usize;
    let mut prev_left = 0usize;
    let mut prev_right = 0usize;

    for ly in 0..inner_h {
        let y = pad + ly;
        let inset = corner_inset(ly, inner_h, radius);
        let left = (pad + inset) as usize;
        let right = (w - pad - inset) as usize;
        let curr_row_start = y as usize * w_usize;

        if left > 0 {
            let bg = bg_color_at_row(plan.bg_top, plan.bg_bottom, y, h);
            let dst_row = &mut dst[curr_row_start..curr_row_start + w_usize];
            dst_row[..left].fill(bg);
            dst_row[right..].fill(bg);
        }

        if left < right {
            if sy == prev_sy && left >= prev_left && right <= prev_right {
                // Reuse already-resampled opaque pixels from the previous identical source row.
                let (earlier, rest) = dst.split_at_mut(curr_row_start);
                rest[left..right]
                    .copy_from_slice(&earlier[prev_row_start + left..prev_row_start + right]);
            } else {
                let src_row_start = sy as usize * w_usize;
                let src_row = &src[src_row_start..src_row_start + w_usize];
                let dst_span = &mut dst[curr_row_start + left..curr_row_start + right];
                let start_lx = left - pad_usize;
                let end_lx = right - pad_usize;

                render_inner_span(dst_span, src_row, start_lx, end_lx, &horiz_mode);

                prev_sy = sy;
                prev_row_start = curr_row_start;
                prev_left = left;
                prev_right = right;
            }
        }

        y_rem += crop_h;
        if y_rem >= inner_h {
            y_rem -= inner_h;
            sy += 1;
            if y_rem >= inner_h {
                y_rem -= inner_h;
                sy += 1;
            }
        }
    }

    // Bottom padding rows.
    for y in (h - pad)..h {
        let bg = bg_color_at_row(plan.bg_top, plan.bg_bottom, y, h);
        let row_start = y as usize * w_usize;
        dst[row_start..row_start + w_usize].fill(bg);
    }
}

#[inline]
fn render_inner_span(
    dst_span: &mut [u32],
    src_row: &[u32],
    start_lx: usize,
    end_lx: usize,
    mode: &HorizMode<'_>,
) {
    match *mode {
        HorizMode::Copy1x { origin_x } => {
            let src_span = &src_row[origin_x + start_lx..origin_x + end_lx];
            for (d, &s) in dst_span.iter_mut().zip(src_span.iter()) {
                *d = s | ALPHA_MASK;
            }
        }
        HorizMode::Scale2x { origin_x } => {
            render_span_2x(dst_span, src_row, origin_x, start_lx, end_lx);
        }
        HorizMode::Scale4x { origin_x } => {
            render_span_4x(dst_span, src_row, origin_x, start_lx, end_lx);
        }
        HorizMode::Lut { map } => {
            gather_row_lut(dst_span, src_row, &map[start_lx..end_lx]);
        }
    }
}

#[inline]
fn render_span_2x(
    mut dst_span: &mut [u32],
    src_row: &[u32],
    origin_x: usize,
    mut start_lx: usize,
    mut end_lx: usize,
) {
    if start_lx & 1 != 0 {
        dst_span[0] = src_row[origin_x + (start_lx >> 1)] | ALPHA_MASK;
        dst_span = &mut dst_span[1..];
        start_lx += 1;
        if start_lx == end_lx {
            return;
        }
    }
    if end_lx & 1 != 0 {
        let last = dst_span.len() - 1;
        dst_span[last] = src_row[origin_x + ((end_lx - 1) >> 1)] | ALPHA_MASK;
        dst_span = &mut dst_span[..last];
        end_lx -= 1;
    }
    let src_span = &src_row[origin_x + (start_lx >> 1)..origin_x + (end_lx >> 1)];
    for (pair, &s) in dst_span.chunks_exact_mut(2).zip(src_span.iter()) {
        let px = s | ALPHA_MASK;
        pair[0] = px;
        pair[1] = px;
    }
}

#[inline]
fn render_span_4x(
    mut dst_span: &mut [u32],
    src_row: &[u32],
    origin_x: usize,
    mut start_lx: usize,
    mut end_lx: usize,
) {
    while start_lx < end_lx && (start_lx & 3) != 0 {
        dst_span[0] = src_row[origin_x + (start_lx >> 2)] | ALPHA_MASK;
        dst_span = &mut dst_span[1..];
        start_lx += 1;
    }
    while start_lx < end_lx && (end_lx & 3) != 0 {
        let last = dst_span.len() - 1;
        dst_span[last] = src_row[origin_x + ((end_lx - 1) >> 2)] | ALPHA_MASK;
        dst_span = &mut dst_span[..last];
        end_lx -= 1;
    }
    if start_lx == end_lx {
        return;
    }
    let src_span = &src_row[origin_x + (start_lx >> 2)..origin_x + (end_lx >> 2)];
    for (quad, &s) in dst_span.chunks_exact_mut(4).zip(src_span.iter()) {
        let px = s | ALPHA_MASK;
        quad[0] = px;
        quad[1] = px;
        quad[2] = px;
        quad[3] = px;
    }
}

#[inline]
fn gather_row_lut(dst_span: &mut [u32], src_row: &[u32], map_span: &[u16]) {
    let len = dst_span.len();
    assert_eq!(len, map_span.len());
    // `map_span` is monotonically non-decreasing, so checking the last index proves every index
    // in `map_span` is strictly less than `src_row.len()`.
    let Some(&last_sx) = map_span.last() else {
        return;
    };
    assert!((last_sx as usize) < src_row.len());

    let src_ptr = src_row.as_ptr();
    let mut dst_ptr = dst_span.as_mut_ptr();
    let mut map_ptr = map_span.as_ptr();
    let chunks = len / 8;

    for _ in 0..chunks {
        // SAFETY:
        // - `chunks * 8 <= len == dst_span.len() == map_span.len()`, so reading 8 `u16`s
        //   (two `u64` words) from `map_ptr` and writing 8 `u32`s to `dst_ptr` are in bounds.
        // - Every `u16` entry in `map_span` is `<= last_sx < src_row.len()`, so all 8 source
        //   loads from `src_ptr` are in bounds.
        unsafe {
            let w0 = map_ptr.cast::<u64>().read_unaligned();
            let w1 = map_ptr.add(4).cast::<u64>().read_unaligned();
            map_ptr = map_ptr.add(8);

            let i0 = (w0 & 0xFFFF) as usize;
            let i1 = ((w0 >> 16) & 0xFFFF) as usize;
            let i2 = ((w0 >> 32) & 0xFFFF) as usize;
            let i3 = (w0 >> 48) as usize;
            let i4 = (w1 & 0xFFFF) as usize;
            let i5 = ((w1 >> 16) & 0xFFFF) as usize;
            let i6 = ((w1 >> 32) & 0xFFFF) as usize;
            let i7 = (w1 >> 48) as usize;

            let p0 = *src_ptr.add(i0) | ALPHA_MASK;
            let p1 = *src_ptr.add(i1) | ALPHA_MASK;
            let p2 = *src_ptr.add(i2) | ALPHA_MASK;
            let p3 = *src_ptr.add(i3) | ALPHA_MASK;
            let p4 = *src_ptr.add(i4) | ALPHA_MASK;
            let p5 = *src_ptr.add(i5) | ALPHA_MASK;
            let p6 = *src_ptr.add(i6) | ALPHA_MASK;
            let p7 = *src_ptr.add(i7) | ALPHA_MASK;

            *dst_ptr = p0;
            *dst_ptr.add(1) = p1;
            *dst_ptr.add(2) = p2;
            *dst_ptr.add(3) = p3;
            *dst_ptr.add(4) = p4;
            *dst_ptr.add(5) = p5;
            *dst_ptr.add(6) = p6;
            *dst_ptr.add(7) = p7;
            dst_ptr = dst_ptr.add(8);
        }
    }

    let rem = len & 7;
    for k in 0..rem {
        // SAFETY: `chunks * 8 + k < len`, and `*map_ptr.add(k) <= last_sx < src_row.len()`.
        unsafe {
            let sx = *map_ptr.add(k) as usize;
            *dst_ptr.add(k) = *src_ptr.add(sx) | ALPHA_MASK;
        }
    }
}
