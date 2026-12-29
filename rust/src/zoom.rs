pub const MAX_DURATION_MS: u32 = 86_400_000;
pub const MAX_NORM_COORD: u32 = 1_000_000;
pub const CLICK_CLUSTER_MERGE_GAP_MS: u32 = 2_500;
pub const LEAD_IN_MS: u32 = 1_000;
pub const POST_CLICK_SPAN_MS: u32 = 500;
pub const MAX_DELAY_MS: u32 = 500;

/// Safe Rust implementation of `suggest_zooms` in `O(clicks + reserved)` time and `O(1)` space.
///
/// Validates all inputs before writing to `out`. Returns `Some(regions_written)` on success
/// or `None` on invalid input.
pub fn suggest_zooms_safe(
    clicks: &[u32],
    reserved: &[u32],
    out: &mut [u32],
    duration: u32,
) -> Option<i32> {
    if !(1..=MAX_DURATION_MS).contains(&duration) {
        return None;
    }
    if clicks.len() % 3 != 0 || reserved.len() % 2 != 0 {
        return None;
    }

    let num_clicks = clicks.len() / 3;
    let num_reserved = reserved.len() / 2;

    if num_clicks > i32::MAX as usize {
        return None;
    }
    let min_out_elems = num_clicks.checked_mul(4)?;
    if out.len() < min_out_elems {
        return None;
    }

    // Validate clicks: sorted nondecreasing t in [0, duration), x/y in [0, 1_000_000].
    let mut prev_click_t = 0u32;
    for i in 0..num_clicks {
        let base = i * 3;
        let t = clicks[base];
        let x = clicks[base + 1];
        let y = clicks[base + 2];
        if t >= duration || x > MAX_NORM_COORD || y > MAX_NORM_COORD {
            return None;
        }
        if i > 0 && t < prev_click_t {
            return None;
        }
        prev_click_t = t;
    }

    // Validate reserved: sorted disjoint half-open [start, end) within [0, duration], start < end.
    let mut prev_res_end = 0u32;
    for j in 0..num_reserved {
        let base = j * 2;
        let start = reserved[base];
        let end = reserved[base + 1];
        if start >= end || end > duration {
            return None;
        }
        if j > 0 && start < prev_res_end {
            return None;
        }
        prev_res_end = end;
    }

    if num_clicks == 0 {
        return Some(0);
    }

    let mut written = 0usize;
    let mut click_idx = 0usize;
    let mut res_idx = 0usize;

    while click_idx < num_clicks {
        let first_base = click_idx * 3;
        let f = clicks[first_base];
        let focus_x = clicks[first_base + 1];
        let focus_y = clicks[first_base + 2];
        let mut l = f;
        click_idx += 1;

        while click_idx < num_clicks {
            let next_t = clicks[click_idx * 3];
            if next_t - l <= CLICK_CLUSTER_MERGE_GAP_MS {
                l = next_t;
                click_idx += 1;
            } else {
                break;
            }
        }

        // Advance past all reserved spans ending at or before `f`.
        while res_idx < num_reserved && reserved[res_idx * 2 + 1] <= f {
            res_idx += 1;
        }

        // Check conflict with the earliest remaining reserved span (`end > f` holds).
        if res_idx < num_reserved && reserved[res_idx * 2] <= l {
            continue;
        }

        let lo = if res_idx > 0 {
            reserved[(res_idx - 1) * 2 + 1]
        } else {
            0
        };
        let hi = if res_idx < num_reserved {
            reserved[res_idx * 2]
        } else {
            duration
        };

        let start = lo.max(f.saturating_sub(LEAD_IN_MS));
        let end = hi.min(l + POST_CLICK_SPAN_MS);
        let lead_slack = (f - start).saturating_sub(MAX_DELAY_MS);
        let delay = MAX_DELAY_MS.min(lead_slack).min(hi - end);

        let out_base = written * 4;
        out[out_base] = start + delay;
        out[out_base + 1] = end + delay;
        out[out_base + 2] = focus_x;
        out[out_base + 3] = focus_y;
        written += 1;
    }

    Some(written as i32)
}
