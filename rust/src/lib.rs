mod blit;
mod camera;
mod overlay;
mod params;
mod render;
mod zoom;

#[cfg(test)]
mod tests;

use std::mem::{align_of, size_of};
use std::slice;

use crate::overlay::draw_overlays;
use crate::params::{validate_and_plan, MAX_DIM, MIN_DIM, PARAMS_LEN, STATE_LEN};
use crate::render::compose_frame;
use crate::zoom::suggest_zooms_safe;

#[inline]
fn checked_byte_range(ptr: *const u32, len: usize) -> Option<(usize, usize)> {
    if ptr.is_null() || (ptr as usize) % align_of::<u32>() != 0 {
        return None;
    }
    let byte_len = len.checked_mul(size_of::<u32>())?;
    if byte_len > isize::MAX as usize {
        return None;
    }
    let start = ptr as usize;
    let end = start.checked_add(byte_len)?;
    Some((start, end))
}

#[inline]
fn ranges_overlap(a: (usize, usize), b: (usize, usize)) -> bool {
    a.0 < b.1 && b.0 < a.1
}

/// Safe Rust entry point implementing the full Project 双镜 frame render contract.
pub fn render_frame_safe(src: &[u32], dst: &mut [u32], params: &[u32], state: &mut [u32]) -> bool {
    let Some(plan) = validate_and_plan(params, state, src.len(), dst.len()) else {
        return false;
    };

    compose_frame(src, dst, &plan);
    draw_overlays(dst, &plan);
    state.copy_from_slice(&plan.next_state);
    true
}

/// C ABI entry point:
/// `int32_t render_frame(const uint32_t *src, size_t src_n, uint32_t *dst, size_t dst_n,
///                       const uint32_t *params, size_t params_n, uint32_t *state, size_t state_n);`
///
/// Returns `1` on success and `0` on invalid arguments/state without mutating `dst` or `state`.
#[no_mangle]
pub unsafe extern "C" fn render_frame(
    src: *const u32,
    src_n: usize,
    dst: *mut u32,
    dst_n: usize,
    params: *const u32,
    params_n: usize,
    state: *mut u32,
    state_n: usize,
) -> i32 {
    let min_pixels = (MIN_DIM as usize) * (MIN_DIM as usize);
    let max_pixels = (MAX_DIM as usize) * (MAX_DIM as usize);
    if params_n != PARAMS_LEN
        || state_n != STATE_LEN
        || src_n != dst_n
        || !(min_pixels..=max_pixels).contains(&src_n)
    {
        return 0;
    }

    let (Some(r_src), Some(r_dst), Some(r_params), Some(r_state)) = (
        checked_byte_range(src, src_n),
        checked_byte_range(dst as *const u32, dst_n),
        checked_byte_range(params, params_n),
        checked_byte_range(state as *const u32, state_n),
    ) else {
        return 0;
    };

    if ranges_overlap(r_src, r_dst)
        || ranges_overlap(r_src, r_params)
        || ranges_overlap(r_src, r_state)
        || ranges_overlap(r_dst, r_params)
        || ranges_overlap(r_dst, r_state)
        || ranges_overlap(r_params, r_state)
    {
        return 0;
    }

    // SAFETY: All four pointers are non-null, properly aligned for `u32`, represent non-overflowing
    // disjoint byte ranges, and lengths are validated before creating Rust slices.
    let src_slice = unsafe { slice::from_raw_parts(src, src_n) };
    let dst_slice = unsafe { slice::from_raw_parts_mut(dst, dst_n) };
    let params_slice = unsafe { slice::from_raw_parts(params, params_n) };
    let state_slice = unsafe { slice::from_raw_parts_mut(state, state_n) };

    i32::from(render_frame_safe(
        src_slice,
        dst_slice,
        params_slice,
        state_slice,
    ))
}

/// C ABI entry point:
/// `int32_t suggest_zooms(const uint32_t *clicks, size_t clicks_n,
///                        const uint32_t *reserved, size_t reserved_n,
///                        uint32_t *out, size_t out_n, uint32_t duration);`
///
/// Returns the number of zoom regions written (`>= 0`) on success, or `-1` on invalid input
/// without mutating `out`.
#[no_mangle]
pub unsafe extern "C" fn suggest_zooms(
    clicks: *const u32,
    clicks_n: usize,
    reserved: *const u32,
    reserved_n: usize,
    out: *mut u32,
    out_n: usize,
    duration: u32,
) -> i32 {
    let (Some(r_clicks), Some(r_reserved), Some(r_out)) = (
        checked_byte_range(clicks, clicks_n),
        checked_byte_range(reserved, reserved_n),
        checked_byte_range(out as *const u32, out_n),
    ) else {
        return -1;
    };

    if ranges_overlap(r_clicks, r_reserved)
        || ranges_overlap(r_clicks, r_out)
        || ranges_overlap(r_reserved, r_out)
    {
        return -1;
    }

    // SAFETY: All three pointers are non-null, properly aligned for `u32`, represent non-overflowing
    // disjoint byte ranges, and are valid for `clicks_n`, `reserved_n`, and `out_n` elements.
    // Zero-length inputs use empty slices so zero-sized caller buffers never create aliasing borrows.
    let clicks_slice = if clicks_n == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(clicks, clicks_n) }
    };
    let reserved_slice = if reserved_n == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(reserved, reserved_n) }
    };
    let out_slice = if out_n == 0 {
        &mut []
    } else {
        unsafe { slice::from_raw_parts_mut(out, out_n) }
    };

    suggest_zooms_safe(clicks_slice, reserved_slice, out_slice, duration).unwrap_or(-1)
}

pub use camera::{CameraFrameC, CameraTrackConfig, ManualRegionC, TracePointC};

/// Write a prefix or the entire track, returning 1 on success and 0 on invalid input.
///
/// # Safety
/// All nonempty buffers must be initialized, aligned, valid for their advertised
/// lengths, and live throughout this call. Output must be exclusively writable.
/// Empty trace and manual arrays may be null. See mac/Tools/CameraTrack.h.
#[no_mangle]
pub unsafe extern "C" fn plan_camera_track(
    config: *const CameraTrackConfig,
    trace: *const TracePointC,
    trace_count: usize,
    manual: *const ManualRegionC,
    manual_count: usize,
    output: *mut CameraFrameC,
    frame_count: usize,
) -> i32 {
    fn range<T>(ptr: *const T, count: usize) -> Option<(usize, usize)> {
        if count == 0 {
            return Some((0, 0));
        }
        let bytes = count.checked_mul(size_of::<T>())?;
        if ptr.is_null() || !ptr.is_aligned() || bytes > isize::MAX as usize {
            return None;
        }
        let start = ptr as usize;
        Some((start, start.checked_add(bytes)?))
    }
    let Some(dest) = range(output, frame_count) else {
        return 0;
    };
    let inputs = [
        range(config, 1),
        range(trace, trace_count),
        range(manual, manual_count),
    ];
    if frame_count == 0
        || inputs
            .iter()
            .any(|input| input.is_none_or(|src| ranges_overlap(src, dest)))
    {
        return 0;
    }
    let samples = if trace_count == 0 {
        &[]
    } else {
        slice::from_raw_parts(trace, trace_count)
    };
    let regions = if manual_count == 0 {
        &[]
    } else {
        slice::from_raw_parts(manual, manual_count)
    };
    let frames = slice::from_raw_parts_mut(output, frame_count);
    i32::from(camera::plan(*config, samples, regions, frames))
}
