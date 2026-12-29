use std::slice;

use crate::{checked_byte_range, params::ALPHA_MASK, ranges_overlap};

#[inline]
fn blend_channel(src: u32, dst: u32, alpha: u32) -> u32 {
    ((src & 255) * alpha + (dst & 255) * (255 - alpha) + 127) / 255
}

/// Composite straight RGBA over the opaque rendered frame, clipping at all four edges.
/// Return 1 on success (including a fully clipped layer), 0 on invalid input.
///
/// # Safety
/// Callers supply disjoint, live buffers of packed little-endian RGBA pixels.
/// Lengths count pixels. Only the destination may be written during this call.
#[no_mangle]
pub unsafe extern "C" fn blit_rgba(
    src: *const u32,
    src_n: usize,
    dst: *mut u32,
    dst_n: usize,
    sw: u32,
    sh: u32,
    dw: u32,
    dh: u32,
    x: i32,
    y: i32,
) -> i32 {
    if sw == 0 || sh == 0 || dw == 0 || dh == 0
        || src_n as u64 != u64::from(sw) * u64::from(sh)
        || dst_n as u64 != u64::from(dw) * u64::from(dh)
    {
        return 0;
    }
    let (Some(r_src), Some(r_dst)) = (checked_byte_range(src, src_n), checked_byte_range(dst, dst_n))
    else {
        return 0;
    };
    if ranges_overlap(r_src, r_dst) {
        return 0;
    }

    let (x, y) = (i64::from(x), i64::from(y));
    let (x0, y0) = (x.max(0), y.max(0));
    let x1 = (x + i64::from(sw)).min(i64::from(dw));
    let y1 = (y + i64::from(sh)).min(i64::from(dh));
    if x0 >= x1 || y0 >= y1 {
        return 1;
    }

    // The buffers are aligned and disjoint, with exact lengths checked above.
    let src = unsafe { slice::from_raw_parts(src, src_n) };
    let dst = unsafe { slice::from_raw_parts_mut(dst, dst_n) };
    let width = (x1 - x0) as usize;
    for row in y0..y1 {
        let s = (row - y) as usize * sw as usize + (x0 - x) as usize;
        let d = row as usize * dw as usize + x0 as usize;
        for (&pixel, base) in src[s..s + width].iter().zip(&mut dst[d..d + width]) {
            match pixel >> 24 {
                0 => continue,
                255 => *base = pixel,
                a => {
                    let r = blend_channel(pixel, *base, a);
                    let g = blend_channel(pixel >> 8, *base >> 8, a);
                    let b = blend_channel(pixel >> 16, *base >> 16, a);
                    *base = r | (g << 8) | (b << 16) | ALPHA_MASK;
                }
            }
        }
    }
    1
}
