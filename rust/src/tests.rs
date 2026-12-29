use crate::overlay::{
    pack_rgb, project_coord, CLICK_RING_COLOR, CURSOR_BORDER_COLOR, CURSOR_FILL_COLOR,
};
use crate::params::{
    ALPHA_MASK, FLAG_AUTO_ZOOM, FLAG_CLICK, FLAG_MANUAL_ZOOM, FLAG_SHOW_POINTER, PARAMS_LEN,
    STATE_LEN,
};
use crate::render::{bg_color_at_row, corner_inset};
use crate::{render_frame, render_frame_safe, suggest_zooms, suggest_zooms_safe};

/// Literal per-pixel reference implementation of `.build/contract.txt` (no shortcuts/fast paths).
fn reference_render_frame(
    src: &[u32],
    dst: &mut [u32],
    params: &[u32; PARAMS_LEN],
    state: &mut [u32; STATE_LEN],
) -> bool {
    let [w, h, t, px, py, flags, zoom_param, pad, r, bg_top, bg_bot, smoothing] = *params;
    if !(16..=8192).contains(&w) || !(16..=8192).contains(&h) {
        return false;
    }
    let n = (w as usize) * (h as usize);
    if src.len() != n || dst.len() != n {
        return false;
    }
    let max_in = w.min(h) / 4;
    if t > 86_400_000
        || px >= w
        || py >= h
        || flags > 15
        || !(100..=400).contains(&zoom_param)
        || pad > max_in
        || r > max_in
        || smoothing > 95
    {
        return false;
    }

    let [init, prev_t, old_sx, old_sy, old_clicked, old_ct, old_fx, old_fy] = *state;
    if init > 1 || old_clicked > 1 {
        return false;
    }
    if init == 0
        && (prev_t != 0
            || old_sx != 0
            || old_sy != 0
            || old_clicked != 0
            || old_ct != 0
            || old_fx != 0
            || old_fy != 0)
    {
        return false;
    }
    if prev_t > t
        || old_sx > (w - 1) * 256
        || old_sy > (h - 1) * 256
        || old_ct > prev_t
        || old_fx >= w
        || old_fy >= h
    {
        return false;
    }

    let (sx_q8, sy_q8) = if init == 0 {
        (px * 256, py * 256)
    } else {
        let s = u64::from(smoothing);
        let sx = (u64::from(old_sx) * s + u64::from(px) * 256 * (100 - s) + 50) / 100;
        let sy = (u64::from(old_sy) * s + u64::from(py) * 256 * (100 - s) + 50) / 100;
        (sx as u32, sy as u32)
    };

    let (clicked, ct, fx, fy) = if (flags & 2) != 0 {
        (1, t, px, py)
    } else {
        (old_clicked, old_ct, old_fx, old_fy)
    };

    let (z, zfx, zfy) = if (flags & 8) != 0 {
        (zoom_param, px, py)
    } else if (flags & 4) != 0 && clicked == 1 {
        let age = t - ct;
        let a = u64::from(age.min(250).min(1750u32.saturating_sub(age)));
        let z_val = 100 + (u64::from(zoom_param - 100) * a * a * (750 - 2 * a) / 15_625_000) as u32;
        (z_val, fx, fy)
    } else {
        (100, 0, 0)
    };

    let cw = w * 100 / z;
    let ch = h * 100 / z;
    let ox = (i64::from(zfx) - i64::from(cw / 2)).clamp(0, i64::from(w - cw)) as u32;
    let oy = (i64::from(zfy) - i64::from(ch / 2)).clamp(0, i64::from(h - ch)) as u32;
    let iw = w - 2 * pad;
    let ih = h - 2 * pad;

    let grad = |y: u32| -> u32 {
        let denom = h - 1;
        let inv = denom - y;
        let rc = ((bg_top & 0xFF) * inv + (bg_bot & 0xFF) * y) / denom;
        let gc = (((bg_top >> 8) & 0xFF) * inv + ((bg_bot >> 8) & 0xFF) * y) / denom;
        let bc = (((bg_top >> 16) & 0xFF) * inv + ((bg_bot >> 16) & 0xFF) * y) / denom;
        rc | (gc << 8) | (bc << 16) | ALPHA_MASK
    };

    for y in 0..h {
        for x in 0..w {
            let idx = (y * w + x) as usize;
            if x < pad || x >= w - pad || y < pad || y >= h - pad {
                dst[idx] = grad(y);
            } else {
                let dx = r.saturating_sub((x - pad).min(w - 1 - pad - x));
                let dy = r.saturating_sub((y - pad).min(h - 1 - pad - y));
                if dx * dx + dy * dy > r * r {
                    dst[idx] = grad(y);
                } else {
                    let sx = ox + (x - pad) * cw / iw;
                    let sy = oy + (y - pad) * ch / ih;
                    dst[idx] = src[(sy * w + sx) as usize] | ALPHA_MASK;
                }
            }
        }
    }

    if (flags & 1) != 0 {
        let proj = |q: u32, o: u32, i_dim: u32, c_dim: u32| -> i64 {
            i64::from(pad) + ((i64::from(q) - i64::from(o)) * i64::from(i_dim)).div_euclid(i64::from(c_dim))
        };

        if clicked == 1 && t - ct < 400 {
            let age = t - ct;
            let ring_r = 10 + i64::from(age / 16);
            let cx = proj(fx, ox, iw, cw);
            let cy = proj(fy, oy, ih, ch);
            for y in 0..h {
                for x in 0..w {
                    let dx = i64::from(x) - cx;
                    let dy = i64::from(y) - cy;
                    let d2 = dx * dx + dy * dy;
                    if d2 >= (ring_r - 2) * (ring_r - 2) && d2 <= ring_r * ring_r {
                        dst[(y * w + x) as usize] = CLICK_RING_COLOR;
                    }
                }
            }
        }

        let cx = proj(sx_q8 / 256, ox, iw, cw);
        let cy = proj(sy_q8 / 256, oy, ih, ch);
        for y in 0..h {
            for x in 0..w {
                let dx = i64::from(x) - cx;
                let dy = i64::from(y) - cy;
                let d2 = dx * dx + dy * dy;
                if d2 <= 36 {
                    dst[(y * w + x) as usize] = CURSOR_FILL_COLOR;
                } else if d2 <= 64 {
                    dst[(y * w + x) as usize] = CURSOR_BORDER_COLOR;
                }
            }
        }
    }

    *state = [1, t, sx_q8, sy_q8, clicked, ct, fx, fy];
    true
}

/// Literal naive `O(clicks * reserved)` reference implementation of `.build/zoom.txt`.
fn reference_suggest_zooms(
    clicks: &[(u32, u32, u32)],
    reserved: &[(u32, u32)],
    duration: u32,
) -> Vec<[u32; 4]> {
    let mut clusters: Vec<(u32, u32, u32, u32)> = Vec::new();
    for &(t, x, y) in clicks {
        if let Some(last) = clusters.last_mut() {
            if t - last.1 <= 2500 {
                last.1 = t;
                continue;
            }
        }
        clusters.push((t, t, x, y));
    }

    let mut out = Vec::new();
    for (f, l, fx, fy) in clusters {
        if reserved.iter().any(|&(a, b)| f < b && l >= a) {
            continue;
        }
        let lo = reserved
            .iter()
            .filter(|&&(_, b)| b <= f)
            .map(|&(_, b)| b)
            .max()
            .unwrap_or(0);
        let hi = reserved
            .iter()
            .filter(|&&(a, _)| a > l)
            .map(|&(a, _)| a)
            .min()
            .unwrap_or(duration);
        let start = lo.max(f.saturating_sub(1000));
        let end = hi.min(l + 500);
        let lead_slack = (f - start).saturating_sub(500);
        let delay = 500u32.min(lead_slack).min(hi - end);
        out.push([start + delay, end + delay, fx, fy]);
    }
    out
}

fn make_pattern_image(w: u32, h: u32) -> Vec<u32> {
    let mut img = vec![0u32; (w * h) as usize];
    for y in 0..h {
        for x in 0..w {
            let r = (x * 7 + y * 3) & 0xFF;
            let g = (x * 5 + y * 11 + 17) & 0xFF;
            let b = (x * 13 + y * 19 + 41) & 0xFF;
            // Deliberately non-opaque input alpha to verify alpha is ignored and forced to 0xFF.
            let a = (x ^ y) & 0x7F;
            img[(y * w + x) as usize] = r | (g << 8) | (b << 16) | (a << 24);
        }
    }
    img
}

#[test]
fn exact_known_pixels_and_state_sequence() {
    let w = 32u32;
    let h = 24u32;
    let src = make_pattern_image(w, h);
    let mut dst = vec![0u32; (w * h) as usize];
    let mut state = [0u32; STATE_LEN];

    let bg_top = pack_rgb(10, 200, 100) & 0x00FF_FFFF; // zero input alpha should be ignored
    let bg_bot = pack_rgb(200, 10, 200) & 0x00FF_FFFF;

    // Frame 0: first frame with click + auto-zoom + show pointer.
    let params0 = [
        w,
        h,
        1000,
        20,
        10,
        FLAG_SHOW_POINTER | FLAG_CLICK | FLAG_AUTO_ZOOM,
        300,
        4,
        4,
        bg_top,
        bg_bot,
        60,
    ];
    assert!(render_frame_safe(&src, &mut dst, &params0, &mut state));
    assert_eq!(state, [1, 1000, 5120, 2560, 1, 1000, 20, 10]);

    // Check top-left padding gradient pixel (y = 0 -> exact bg_top, opaque).
    assert_eq!(dst[0], pack_rgb(10, 200, 100));
    // Check bottom-left padding gradient pixel (y = 23 -> exact bg_bot, opaque).
    assert_eq!(dst[(23 * w) as usize], pack_rgb(200, 10, 200));

    // Projected focus & smooth cursor both at cx = 4 + floor(20*24/32) = 19, cy = 4 + floor(10*16/24) = 10.
    // At age = 0, ring R = 10 -> inner^2 = 64, outer^2 = 100.
    // (29, 10): d2 = 100, lies in right padding (x >= 28), overwritten by click ring #FFAC44.
    assert_eq!(dst[(10 * w + 29) as usize], CLICK_RING_COLOR);
    // (28, 10): d2 = 81 -> click ring #FFAC44.
    assert_eq!(dst[(10 * w + 28) as usize], CLICK_RING_COLOR);
    // (27, 10): d2 = 64 -> cursor drawn AFTER click ring overwrites with border #182335.
    assert_eq!(dst[(10 * w + 27) as usize], CURSOR_BORDER_COLOR);
    // (26, 10): d2 = 49 -> cursor border #182335.
    assert_eq!(dst[(10 * w + 26) as usize], CURSOR_BORDER_COLOR);
    // (25, 10): d2 = 36 -> cursor fill #FFFFFF.
    assert_eq!(dst[(10 * w + 25) as usize], CURSOR_FILL_COLOR);
    // (19, 10): d2 = 0 -> cursor fill #FFFFFF.
    assert_eq!(dst[(10 * w + 19) as usize], CURSOR_FILL_COLOR);

    // Verify exact color channel packing of #FFAC44 and #182335.
    assert_eq!(CLICK_RING_COLOR, 0xFF44_ACFF);
    assert_eq!(CURSOR_FILL_COLOR, 0xFFFF_FFFF);
    assert_eq!(CURSOR_BORDER_COLOR, 0xFF35_2318);

    // Frame 1: t = 1125 (age = 125 -> exact midpoint smoothstep z = 200).
    let params1 = [
        w,
        h,
        1125,
        10,
        20,
        FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM,
        300,
        4,
        4,
        bg_top,
        bg_bot,
        60,
    ];
    let mut ref_dst = vec![0u32; (w * h) as usize];
    let mut ref_state = state;
    assert!(render_frame_safe(&src, &mut dst, &params1, &mut state));
    assert!(reference_render_frame(
        &src,
        &mut ref_dst,
        &params1,
        &mut ref_state
    ));
    assert_eq!(state, [1, 1125, 4096, 3584, 1, 1000, 20, 10]);
    assert_eq!(state, ref_state);
    assert_eq!(dst, ref_dst);

    // Frame 2: t = 1250 (age = 250 -> peak zoom 400%, testing > u32::MAX intermediate).
    let params2 = [
        w,
        h,
        1250,
        15,
        12,
        FLAG_AUTO_ZOOM, // hidden pointer: suppresses both overlays
        400,
        0,
        0,
        bg_top,
        bg_bot,
        50,
    ];
    ref_state = state;
    assert!(render_frame_safe(&src, &mut dst, &params2, &mut state));
    assert!(reference_render_frame(
        &src,
        &mut ref_dst,
        &params2,
        &mut ref_state
    ));
    assert_eq!(dst, ref_dst);
    // At zoom = 400%: cw = 8, ch = 6, focus = (20, 10) -> ox = 20 - 4 = 16, oy = 10 - 3 = 7.
    // Pixel (0, 0) must come directly from src(16, 7) with alpha forced to 0xFF.
    assert_eq!(dst[0], src[(7 * w + 16) as usize] | ALPHA_MASK);
    // Pixel (31, 23) must come from src(16 + 31*8/32, 7 + 23*6/24) = src(23, 12).
    assert_eq!(
        dst[(23 * w + 31) as usize],
        src[(12 * w + 23) as usize] | ALPHA_MASK
    );
    // Every output pixel must be opaque.
    assert!(dst.iter().all(|&p| (p >> 24) == 0xFF));
}

#[test]
fn exact_gradient_and_rounded_corners() {
    let w = 20u32;
    let h = 20u32;
    let src = vec![pack_rgb(1, 2, 3) & 0x00FF_FFFF; (w * h) as usize];
    let mut dst = vec![0u32; (w * h) as usize];
    let mut state = [0u32; STATE_LEN];

    let bg_top = pack_rgb(10, 200, 100);
    let bg_bot = pack_rgb(200, 10, 200);
    let params = [w, h, 0, 10, 10, 0, 100, 2, 4, bg_top, bg_bot, 0];

    assert!(render_frame_safe(&src, &mut dst, &params, &mut state));

    // Exact row 5 gradient: r = (10*14+200*5)/19 = 60, g = (200*14+10*5)/19 = 150, b = (100*14+200*5)/19 = 126.
    assert_eq!(bg_color_at_row(bg_top, bg_bot, 5, 20), pack_rgb(60, 150, 126));
    assert_eq!(dst[(5 * w) as usize], pack_rgb(60, 150, 126));

    // Corner checks inside pad=2..18, r=4:
    let img_px = pack_rgb(1, 2, 3);
    // (2, 2): lx=0, ly=0 -> dx=4, dy=4 -> d2=32 > 16 -> gradient.
    assert_eq!(dst[(2 * w + 2) as usize], bg_color_at_row(bg_top, bg_bot, 2, 20));
    // (3, 3): lx=1, ly=1 -> dx=3, dy=3 -> d2=18 > 16 -> gradient.
    assert_eq!(dst[(3 * w + 3) as usize], bg_color_at_row(bg_top, bg_bot, 3, 20));
    // (4, 3): lx=2, ly=1 -> dx=2, dy=3 -> d2=13 <= 16 -> image.
    assert_eq!(dst[(3 * w + 4) as usize], img_px);
    // (2, 6): lx=0, ly=4 -> dx=4, dy=0 -> d2=16 <= 16 -> image.
    assert_eq!(dst[(6 * w + 2) as usize], img_px);

    // Exhaustive verification of `corner_inset` against exact `dx*dx + dy*dy > r*r`.
    for inner in [8u32, 9, 10, 15, 16, 17, 32, 33, 64] {
        for r in 0..=(inner / 2) {
            for ly in 0..inner {
                let inset = corner_inset(ly, inner, r);
                let dy = r.saturating_sub(ly.min(inner - 1 - ly));
                for lx in 0..inner {
                    let dx = r.saturating_sub(lx.min(inner - 1 - lx));
                    let is_grad_naive = dx * dx + dy * dy > r * r;
                    let is_grad_fast = lx < inset || lx >= inner - inset;
                    assert_eq!(
                        is_grad_fast, is_grad_naive,
                        "mismatch inner={inner} r={r} lx={lx} ly={ly} inset={inset}"
                    );
                }
            }
        }
    }
}

#[test]
fn signed_mathematical_floor_projection() {
    // q = 9, O = 10, I = 16, C = 10, pad = 3 -> (9 - 10) * 16 = -16, floor(-16/10) = -2 -> 3 - 2 = 1.
    assert_eq!(project_coord(9, 10, 16, 10, 3), 1);
    // q = 9, O = 10, I = 10, C = 10, pad = 0 -> -10 / 10 = -1.
    assert_eq!(project_coord(9, 10, 10, 10, 0), -1);
    // q = 0, O = 30, I = 80, C = 50, pad = 10 -> floor(-2400/50) = -48 -> -38.
    assert_eq!(project_coord(0, 30, 80, 50, 10), -38);
    // q = 29, O = 30, I = 80, C = 50, pad = 10 -> floor(-80/50) = -2 -> 8.
    assert_eq!(project_coord(29, 30, 80, 50, 10), 8);
}

#[test]
fn manual_zoom_priority_smoothing_rounding_and_hidden_pointer() {
    let w = 40u32;
    let h = 30u32;
    let src = make_pattern_image(w, h);
    let mut dst = vec![0u32; (w * h) as usize];
    let mut ref_dst = vec![0u32; (w * h) as usize];

    // Verify smoothing +50 rounding boundary: old=1, raw=0, s=50 -> (50+50)/100 = 1; s=49 -> (49+50)/100 = 0.
    let mut state_a = [1, 100, 1, 1, 0, 0, 0, 0];
    let params_a = [w, h, 100, 0, 0, 0, 100, 0, 0, 0, 0, 50];
    assert!(render_frame_safe(&src, &mut dst, &params_a, &mut state_a));
    assert_eq!(state_a[2], 1);
    assert_eq!(state_a[3], 1);

    let mut state_b = [1, 100, 1, 1, 0, 0, 0, 0];
    let params_b = [w, h, 100, 0, 0, 0, 100, 0, 0, 0, 0, 49];
    assert!(render_frame_safe(&src, &mut dst, &params_b, &mut state_b));
    assert_eq!(state_b[2], 0);
    assert_eq!(state_b[3], 0);

    // Manual zoom overrides auto zoom and focuses on current raw pointer, while click ring still draws around recorded click.
    let mut state = [1, 100, 20 * 256, 15 * 256, 1, 50, 10, 10];
    let mut ref_state = state;
    let params = [
        w,
        h,
        200,
        35,
        25,
        FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM | FLAG_MANUAL_ZOOM,
        250,
        3,
        5,
        pack_rgb(30, 40, 50),
        pack_rgb(80, 90, 100),
        75,
    ];
    assert!(render_frame_safe(&src, &mut dst, &params, &mut state));
    assert!(reference_render_frame(
        &src,
        &mut ref_dst,
        &params,
        &mut ref_state
    ));
    assert_eq!(state, ref_state);
    assert_eq!(dst, ref_dst);

    // Hidden pointer suppresses BOTH click ring and cursor, even on click frame.
    let mut state_hidden = [0u32; STATE_LEN];
    let mut dst_hidden = vec![0u32; (w * h) as usize];
    let params_hidden = [w, h, 500, 12, 14, FLAG_CLICK, 100, 0, 0, 0, 0, 0];
    assert!(render_frame_safe(
        &src,
        &mut dst_hidden,
        &params_hidden,
        &mut state_hidden
    ));
    // State still records click!
    assert_eq!(state_hidden, [1, 500, 12 * 256, 14 * 256, 1, 500, 12, 14]);
    // Image has zero overlay pixels (identical to opaque copy of src).
    for (d, s) in dst_hidden.iter().zip(src.iter()) {
        assert_eq!(*d, *s | ALPHA_MASK);
    }
}

#[test]
fn differential_render_frame_against_naive_oracle() {
    let configs: &[(u32, u32, u32, u32, u32, u32)] = &[
        // (w, h, pad, radius, zoom, flags)
        (16, 16, 0, 0, 100, 0),
        (16, 16, 4, 4, 100, FLAG_SHOW_POINTER | FLAG_CLICK),
        (16, 16, 4, 4, 400, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM),
        (17, 19, 4, 4, 137, FLAG_SHOW_POINTER | FLAG_CLICK | FLAG_AUTO_ZOOM),
        (32, 32, 0, 0, 200, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM), // exact 2x fast path
        (32, 32, 0, 8, 200, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM), // exact 2x + corners
        (32, 32, 0, 0, 400, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM), // exact 4x fast path
        (32, 32, 4, 6, 400, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM), // general LUT + corners
        (64, 48, 8, 12, 200, FLAG_SHOW_POINTER | FLAG_CLICK | FLAG_AUTO_ZOOM), // pad + corners + auto zoom
        (65, 49, 12, 12, 333, FLAG_SHOW_POINTER | FLAG_CLICK | FLAG_AUTO_ZOOM),
        (96, 32, 8, 8, 150, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM), // cw == 64, inner_w == 80
        (80, 40, 10, 5, 133, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM), // cw == 60 == inner_w (Copy1x with pad!)
        (120, 60, 0, 15, 100, FLAG_SHOW_POINTER),                  // pad == 0 with corners
    ];

    for &(w, h, pad, radius, zoom, base_flags) in configs {
        let src = make_pattern_image(w, h);
        let mut dst_fast = vec![0xDEAD_BEEFu32; (w * h) as usize];
        let mut dst_ref = vec![0xDEAD_BEEFu32; (w * h) as usize];
        let mut state_fast = [0u32; STATE_LEN];
        let mut state_ref = [0u32; STATE_LEN];

        let timeline = [
            (0u32, 0u32, 0u32, base_flags | FLAG_CLICK),
            (15, w / 2, h / 2, base_flags & !FLAG_CLICK),
            (125, w - 1, h - 1, base_flags & !FLAG_CLICK),
            (250, w / 3, h / 3, base_flags & !FLAG_CLICK),
            (399, 1, h - 2, base_flags & !FLAG_CLICK),
            (400, w - 2, 1, base_flags & !FLAG_CLICK),
            (1500, w / 4, (3 * h) / 4, base_flags & !FLAG_CLICK),
            (1625, (3 * w) / 4, h / 4, base_flags & !FLAG_CLICK),
            (1750, w / 2, 0, base_flags & !FLAG_CLICK),
        ];

        for (step, &(t, px, py, flags)) in timeline.iter().enumerate() {
            let bg_top = if step % 2 == 0 {
                pack_rgb(20, 40, 220)
            } else {
                pack_rgb(77, 77, 77)
            };
            let bg_bot = if step % 2 == 0 {
                pack_rgb(230, 10, 30)
            } else {
                pack_rgb(77, 77, 77)
            };
            let params = [w, h, t, px, py, flags, zoom, pad, radius, bg_top, bg_bot, 70];
            assert!(render_frame_safe(&src, &mut dst_fast, &params, &mut state_fast));
            assert!(reference_render_frame(
                &src,
                &mut dst_ref,
                &params,
                &mut state_ref
            ));
            assert_eq!(
                state_fast, state_ref,
                "state mismatch w={w} h={h} pad={pad} r={radius} z={zoom} step={step}"
            );
            assert_eq!(
                dst_fast, dst_ref,
                "pixel mismatch w={w} h={h} pad={pad} r={radius} z={zoom} step={step}"
            );
        }
    }
}

#[test]
fn render_frame_rejects_malformed_inputs_without_mutation() {
    let w = 24u32;
    let h = 20u32;
    let n = (w * h) as usize;
    let src = make_pattern_image(w, h);
    let valid_params = [w, h, 500, 10, 10, 1, 150, 2, 2, 0, 0, 50];
    let sentinel_dst = vec![0xCAFE_BABEu32; n];
    let valid_init_state = [1, 200, 10 * 256, 10 * 256, 1, 100, 5, 5];

    // 1. Parameter range errors.
    let bad_params_list: Vec<[u32; PARAMS_LEN]> = vec![
        [15, h, 500, 0, 0, 0, 100, 0, 0, 0, 0, 0],            // w < 16
        [8193, h, 500, 0, 0, 0, 100, 0, 0, 0, 0, 0],          // w > 8192
        [w, 15, 500, 0, 0, 0, 100, 0, 0, 0, 0, 0],            // h < 16
        [w, 8193, 500, 0, 0, 0, 100, 0, 0, 0, 0, 0],          // h > 8192
        [w, h, 86_400_001, 0, 0, 0, 100, 0, 0, 0, 0, 0],      // time > max
        [w, h, 500, w, 0, 0, 100, 0, 0, 0, 0, 0],             // pointer_x == w
        [w, h, 500, 0, h, 0, 100, 0, 0, 0, 0, 0],             // pointer_y == h
        [w, h, 500, 0, 0, 16, 100, 0, 0, 0, 0, 0],            // flags > 15
        [w, h, 500, 0, 0, 0, 99, 0, 0, 0, 0, 0],              // zoom < 100
        [w, h, 500, 0, 0, 0, 401, 0, 0, 0, 0, 0],             // zoom > 400
        [w, h, 500, 0, 0, 0, 100, 6, 0, 0, 0, 0],             // pad > min(24,20)/4 = 5
        [w, h, 500, 0, 0, 0, 100, 0, 6, 0, 0, 0],             // radius > 5
        [w, h, 500, 0, 0, 0, 100, 0, 0, 0, 0, 96],            // smoothing > 95
    ];

    for bad_params in bad_params_list {
        let mut dst = sentinel_dst.clone();
        let mut state = valid_init_state;
        let ret = unsafe {
            render_frame(
                src.as_ptr(),
                n,
                dst.as_mut_ptr(),
                n,
                bad_params.as_ptr(),
                PARAMS_LEN,
                state.as_mut_ptr(),
                STATE_LEN,
            )
        };
        assert_eq!(ret, 0, "expected rejection for params={bad_params:?}");
        assert_eq!(dst, sentinel_dst);
        assert_eq!(state, valid_init_state);
    }

    // 2. State invariant errors.
    let bad_states: Vec<[u32; STATE_LEN]> = vec![
        [2, 200, 0, 0, 0, 0, 0, 0],                  // non-bool initialized
        [1, 200, 0, 0, 2, 0, 0, 0],                  // non-bool clicked
        [0, 1, 0, 0, 0, 0, 0, 0],                    // uninitialized with nonzero prev_t
        [0, 0, 0, 0, 1, 0, 0, 0],                    // uninitialized with clicked=1
        [1, 501, 0, 0, 0, 0, 0, 0],                  // prev_t > t (500)
        [1, 200, (w - 1) * 256 + 1, 0, 0, 0, 0, 0],  // smooth_x out of range
        [1, 200, 0, (h - 1) * 256 + 1, 0, 0, 0, 0],  // smooth_y out of range
        [1, 200, 0, 0, 1, 201, 0, 0],                // click_time > prev_t
        [1, 200, 0, 0, 1, 100, w, 0],                // focus_x >= w
        [1, 200, 0, 0, 1, 100, 0, h],                // focus_y >= h
    ];

    for bad_state in bad_states {
        let mut dst = sentinel_dst.clone();
        let mut state = bad_state;
        let ret = unsafe {
            render_frame(
                src.as_ptr(),
                n,
                dst.as_mut_ptr(),
                n,
                valid_params.as_ptr(),
                PARAMS_LEN,
                state.as_mut_ptr(),
                STATE_LEN,
            )
        };
        assert_eq!(ret, 0, "expected rejection for state={bad_state:?}");
        assert_eq!(dst, sentinel_dst);
        assert_eq!(state, bad_state);
    }

    // 3. FFI length, null, alignment, and overlap errors.
    let mut dst = sentinel_dst.clone();
    let mut state = valid_init_state;
    unsafe {
        // Wrong lengths
        assert_eq!(
            render_frame(src.as_ptr(), n - 1, dst.as_mut_ptr(), n, valid_params.as_ptr(), PARAMS_LEN, state.as_mut_ptr(), STATE_LEN),
            0
        );
        assert_eq!(
            render_frame(src.as_ptr(), n, dst.as_mut_ptr(), n - 1, valid_params.as_ptr(), PARAMS_LEN, state.as_mut_ptr(), STATE_LEN),
            0
        );
        assert_eq!(
            render_frame(src.as_ptr(), n, dst.as_mut_ptr(), n, valid_params.as_ptr(), 11, state.as_mut_ptr(), STATE_LEN),
            0
        );
        assert_eq!(
            render_frame(src.as_ptr(), n, dst.as_mut_ptr(), n, valid_params.as_ptr(), PARAMS_LEN, state.as_mut_ptr(), 7),
            0
        );
        // Null pointers
        assert_eq!(
            render_frame(std::ptr::null(), n, dst.as_mut_ptr(), n, valid_params.as_ptr(), PARAMS_LEN, state.as_mut_ptr(), STATE_LEN),
            0
        );
        assert_eq!(
            render_frame(src.as_ptr(), n, std::ptr::null_mut(), n, valid_params.as_ptr(), PARAMS_LEN, state.as_mut_ptr(), STATE_LEN),
            0
        );
        assert_eq!(
            render_frame(src.as_ptr(), n, dst.as_mut_ptr(), n, std::ptr::null(), PARAMS_LEN, state.as_mut_ptr(), STATE_LEN),
            0
        );
        assert_eq!(
            render_frame(src.as_ptr(), n, dst.as_mut_ptr(), n, valid_params.as_ptr(), PARAMS_LEN, std::ptr::null_mut(), STATE_LEN),
            0
        );
        // Misaligned pointer
        let misaligned = (src.as_ptr() as *const u8).add(1) as *const u32;
        assert_eq!(
            render_frame(misaligned, n, dst.as_mut_ptr(), n, valid_params.as_ptr(), PARAMS_LEN, state.as_mut_ptr(), STATE_LEN),
            0
        );
        // Overlapping src and dst (identical buffer and partial overlap)
        assert_eq!(
            render_frame(dst.as_ptr(), n, dst.as_mut_ptr(), n, valid_params.as_ptr(), PARAMS_LEN, state.as_mut_ptr(), STATE_LEN),
            0
        );
        let mut big = vec![0x1122_3344u32; n + 10];
        assert_eq!(
            render_frame(big.as_ptr(), n, big.as_mut_ptr().add(5), n, valid_params.as_ptr(), PARAMS_LEN, state.as_mut_ptr(), STATE_LEN),
            0
        );
    }
    assert_eq!(dst, sentinel_dst);
    assert_eq!(state, valid_init_state);
}

#[test]
fn suggest_zooms_exact_cases() {
    // 1. Cluster merge exact boundary: gap == 2500 merges, gap == 2501 splits.
    let clicks = [
        2000, 111_111, 222_222, // cluster 1 start (focus kept!)
        4500, 333_333, 444_444, // gap = 2500 -> merged
        7000, 555_555, 666_666, // gap = 2500 -> merged (l = 7000)
        9501, 777_777, 888_888, // gap = 2501 -> new cluster 2
    ];
    let mut out = [0u32; 16];
    let count = suggest_zooms_safe(&clicks, &[], &mut out, 20_000).unwrap();
    assert_eq!(count, 2);
    // Cluster 1: f=2000, l=7000 -> start=1000, end=7500, delay=500 -> [1500, 8000, 111_111, 222_222].
    assert_eq!(&out[0..4], &[1500, 8000, 111_111, 222_222]);
    // Cluster 2: f=9501, l=9501 -> start=8501, end=10001, delay=500 -> [9001, 10501, 777_777, 888_888].
    assert_eq!(&out[4..8], &[9001, 10501, 777_777, 888_888]);

    // 2. Early click: f = 200 -> start clamped to 0, lead = 200 < 500 -> delay = 0!
    let early = [200, 500_000, 500_000];
    let mut out_early = [0u32; 4];
    assert_eq!(suggest_zooms_safe(&early, &[], &mut out_early, 5000), Some(1));
    assert_eq!(out_early, [0, 700, 500_000, 500_000]);

    // Early click with partial slack: f = 700 -> start = 0, lead_slack = 200 -> delay = 200 -> [200, 1400].
    let early2 = [700, 10_000, 20_000];
    assert_eq!(suggest_zooms_safe(&early2, &[], &mut out_early, 5000), Some(1));
    assert_eq!(out_early, [200, 1400, 10_000, 20_000]);

    // 3. Delay limited by clip end: f=2000, l=2000, duration=2700 -> start=1000, end=2500, hi-end=200 -> delay=200.
    let near_end = [2000, 123, 456];
    assert_eq!(suggest_zooms_safe(&near_end, &[], &mut out_early, 2700), Some(1));
    assert_eq!(out_early, [1200, 2700, 123, 456]);

    // Click right before EOF: f=2499, duration=2500 -> start=1499, end=2500, hi-end=0 -> delay=0.
    let at_end = [2499, 1, 2];
    assert_eq!(suggest_zooms_safe(&at_end, &[], &mut out_early, 2500), Some(1));
    assert_eq!(out_early, [1499, 2500, 1, 2]);

    // 4. Manual reserved conflicts and boundary adjacency.
    // Reserved: [1000, 2000), [5000, 6000), [9000, 10000)
    let reserved = [1000, 2000, 5000, 6000, 9000, 10000];
    let clicks_res = [
        // Cluster A: f=1000 (inside [1000, 2000) since f<2000 && l>=1000) -> SKIP
        1000, 1, 1,
        // Cluster B: f=2000 (exact end of [1000, 2000) -> NO conflict!), l=2000
        // lo=2000, hi=5000 -> start=2000, end=2500, lead_slack=0 -> delay=0 -> [2000, 2500]
        // Note: gap 2000-1000 <= 2500 would merge A and B! Let's separate them cleanly instead.
        4800, 2, 2,
    ];
    // Cluster [1000..4800] (gap 3800 > 2500 -> separate!):
    // Cluster 1 (f=1000, l=1000) conflicts with [1000, 2000) -> skipped.
    // Cluster 2 (f=4800, l=4800): lo=2000, hi=5000 -> start=3800, end=5000, hi-end=0 -> delay=0 -> [3800, 5000].
    let mut out_res = [0u32; 8];
    assert_eq!(
        suggest_zooms_safe(&clicks_res, &reserved, &mut out_res, 15_000),
        Some(1)
    );
    assert_eq!(&out_res[0..4], &[3800, 5000, 2, 2]);

    // Click exactly at reserved end b == f (NO conflict) and multi-click spanning a reserved interval (CONFLICT).
    let reserved2 = [1000, 2000, 6000, 7000];
    let clicks2 = [
        2000, 10, 20, // Cluster 1: f=2000 == b=2000 -> NO conflict! lo=2000, hi=6000 -> start=2000, end=2500, delay=0 -> [2000, 2500]
        5500, 30, 40, // Cluster 2: f=5500, l=7500 spans [6000, 7000) -> f<7000 && l>=6000 -> CONFLICT -> SKIP
        7500, 50, 60,
        11000, 70, 80, // Cluster 3: f=11000 -> lo=7000, hi=12000 -> start=10000, end=11500, delay=500 -> [10500, 12000]
    ];
    let mut out2 = [0u32; 16];
    assert_eq!(
        suggest_zooms_safe(&clicks2, &reserved2, &mut out2, 12_000),
        Some(2)
    );
    assert_eq!(&out2[0..4], &[2000, 2500, 10, 20]);
    assert_eq!(&out2[4..8], &[10500, 12000, 70, 80]);

    // 5. Zero clicks -> returns 0 cleanly, even with 0-length out buffer.
    let mut empty_out: [u32; 0] = [];
    assert_eq!(suggest_zooms_safe(&[], &reserved2, &mut empty_out, 12_000), Some(0));
}

#[test]
fn differential_suggest_zooms_against_naive_oracle() {
    // Deterministic PRNG sweep covering adjacent reserved spans, equal-timestamp clicks,
    // tight gaps, boundary merges, and conflicts.
    let mut seed = 0x1234_5678_9ABC_DEF0u64;
    let mut next_u32 = || -> u32 {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (seed >> 32) as u32
    };

    for _case in 0..200 {
        let duration = 1 + (next_u32() % 50_000);
        let n_clicks = (next_u32() % 25) as usize;
        let mut click_tuples = Vec::with_capacity(n_clicks);
        for _ in 0..n_clicks {
            click_tuples.push((
                next_u32() % duration,
                next_u32() % 1_000_001,
                next_u32() % 1_000_001,
            ));
        }
        click_tuples.sort_by_key(|&(t, _, _)| t);

        let n_res = (next_u32() % 10) as usize;
        let mut pts = Vec::with_capacity(n_res * 2);
        for _ in 0..(n_res * 2) {
            pts.push(next_u32() % (duration + 1));
        }
        pts.sort_unstable();
        let mut res_pairs = Vec::new();
        for pair in pts.chunks_exact(2) {
            if pair[0] < pair[1] {
                res_pairs.push((pair[0], pair[1]));
            }
        }

        let flat_clicks: Vec<u32> = click_tuples
            .iter()
            .flat_map(|&(t, x, y)| [t, x, y])
            .collect();
        let flat_res: Vec<u32> = res_pairs.iter().flat_map(|&(a, b)| [a, b]).collect();
        let mut out = vec![0u32; n_clicks * 4];

        let written = suggest_zooms_safe(&flat_clicks, &flat_res, &mut out, duration).unwrap() as usize;
        let expected = reference_suggest_zooms(&click_tuples, &res_pairs, duration);

        assert_eq!(written, expected.len());
        for (i, exp) in expected.iter().enumerate() {
            assert_eq!(&out[i * 4..i * 4 + 4], exp);
        }
    }
}

#[test]
fn suggest_zooms_rejects_malformed_inputs_without_mutation() {
    let sentinel = [0xBAD0_CAFEu32; 8];
    let valid_clicks = [1000u32, 500_000, 500_000];
    let valid_res = [200u32, 400];

    let check_invalid = |clicks: &[u32], reserved: &[u32], out_len: usize, duration: u32| {
        let mut out = vec![0xBAD0_CAFEu32; out_len];
        let ret = suggest_zooms_safe(clicks, reserved, &mut out, duration);
        assert_eq!(ret, None);
        assert!(out.iter().all(|&v| v == 0xBAD0_CAFE));
    };

    // Bad duration
    check_invalid(&valid_clicks, &valid_res, 4, 0);
    check_invalid(&valid_clicks, &valid_res, 4, 86_400_001);
    // Bad lengths
    check_invalid(&[100, 200], &[], 4, 5000);       // clicks_n % 3 != 0
    check_invalid(&valid_clicks, &[100], 4, 5000);  // reserved_n % 2 != 0
    check_invalid(&valid_clicks, &[], 3, 5000);     // out_n < clicks * 4
    // Bad click values
    check_invalid(&[5000, 0, 0], &[], 4, 5000);          // t == duration
    check_invalid(&[100, 1_000_001, 0], &[], 4, 5000);   // x > 1_000_000
    check_invalid(&[100, 0, 1_000_001], &[], 4, 5000);   // y > 1_000_000
    check_invalid(&[2000, 0, 0, 1999, 0, 0], &[], 8, 5000); // unsorted clicks
    // Bad reserved values
    check_invalid(&[], &[500, 500], 4, 5000);            // start == end
    check_invalid(&[], &[600, 500], 4, 5000);            // start > end
    check_invalid(&[], &[4000, 5001], 4, 5000);          // end > duration
    check_invalid(&[], &[100, 500, 499, 800], 4, 5000);  // overlapping reserved

    // FFI null, misaligned, and overlapping pointer checks (including 0-length null!).
    let mut out = sentinel;
    let dummy = [0u32; 1];
    unsafe {
        // Null rejected even for 0 length
        assert_eq!(
            suggest_zooms(std::ptr::null(), 0, dummy.as_ptr(), 0, out.as_mut_ptr(), 0, 5000),
            -1
        );
        assert_eq!(
            suggest_zooms(dummy.as_ptr(), 0, std::ptr::null(), 0, out.as_mut_ptr(), 0, 5000),
            -1
        );
        assert_eq!(
            suggest_zooms(dummy.as_ptr(), 0, dummy.as_ptr(), 0, std::ptr::null_mut(), 0, 5000),
            -1
        );
        // Misaligned pointer rejected even for 0 length
        let misaligned = (dummy.as_ptr() as *const u8).add(1) as *const u32;
        assert_eq!(
            suggest_zooms(misaligned, 0, dummy.as_ptr(), 0, out.as_mut_ptr(), 0, 5000),
            -1
        );
        // Overlapping non-empty clicks and out
        let mut shared = [1000u32, 0, 0, 0];
        assert_eq!(
            suggest_zooms(shared.as_ptr(), 3, valid_res.as_ptr(), 2, shared.as_mut_ptr(), 4, 5000),
            -1
        );
    // Valid 0-length FFI call with non-null aligned disjoint pointers succeeds with 0
        let a = [0u32; 1];
        let b = [0u32; 1];
        let mut c = [0xBAD0_CAFEu32; 1];
        assert_eq!(suggest_zooms(a.as_ptr(), 0, b.as_ptr(), 0, c.as_mut_ptr(), 0, 5000), 0);
        assert_eq!(c[0], 0xBAD0_CAFE);
    }
    assert_eq!(out, sentinel);
}

#[test]
fn render_frame_edge_boundaries_and_offscreen_overlays() {
    // 1. Exact min dimensions 16x16 with max pad=4, max radius=4 -> inner=8==2*r, ly=0 is 100% gradient.
    let w = 16u32;
    let h = 16u32;
    let src = vec![pack_rgb(9, 8, 7); (w * h) as usize];
    let mut dst = vec![0u32; (w * h) as usize];
    let mut state = [0u32; STATE_LEN];
    let bg_top = pack_rgb(100, 120, 140);
    let bg_bot = pack_rgb(100, 120, 140);
    let params = [w, h, 86_400_000, 15, 15, 0, 100, 4, 4, bg_top, bg_bot, 95];
    assert!(render_frame_safe(&src, &mut dst, &params, &mut state));
    // Row y=4 (ly=0): dx>=1 everywhere, dy=4 -> dx^2+16 > 16 everywhere -> entire row is gradient!
    for x in 0..w {
        assert_eq!(dst[(4 * w + x) as usize], bg_top);
    }
    // Nondecreasing exact max timestamp prev_t == time_ms == 86_400_000 must succeed.
    assert!(render_frame_safe(&src, &mut dst, &params, &mut state));

    // 2. Click ring exact age=399 (drawn, R=34) vs age=400 (not drawn), plus off-screen projected focus
    // whose ring arc still clips into the frame.
    let w2 = 64u32;
    let h2 = 64u32;
    let src2 = vec![pack_rgb(10, 20, 30); (w2 * h2) as usize];
    let mut dst399 = vec![0u32; (w2 * h2) as usize];
    let mut dst400 = vec![0u32; (w2 * h2) as usize];
    // Manual zoom 400% (cw=16, ch=16) focused at (56, 32) -> ox=48, oy=24.
    // Cursor projects to (32, 32). Recorded click at (47, 26) projects to cx=-4, cy=8 (off-screen left).
    // At age=399: R = 10 + 399/16 = 34 -> cx + R = 30 -> ring crosses (30, 8) inside output frame!
    let mut st399 = [1, 1000, 56 * 256, 32 * 256, 1, 1000, 47, 26];
    let p399 = [
        w2,
        h2,
        1399,
        56,
        32,
        FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM,
        400,
        0,
        0,
        0,
        0,
        0,
    ];
    assert!(render_frame_safe(&src2, &mut dst399, &p399, &mut st399));
    assert_eq!(dst399[(8 * w2 + 30) as usize], CLICK_RING_COLOR);
    assert_eq!(dst399[(8 * w2 + 28) as usize], CLICK_RING_COLOR); // d2 = 32^2 = (R-2)^2
    assert_eq!(dst399[(8 * w2 + 27) as usize], pack_rgb(10, 20, 30)); // inside hollow ring

    let mut st400 = [1, 1000, 56 * 256, 32 * 256, 1, 1000, 47, 26];
    let p400 = [
        w2,
        h2,
        1400,
        56,
        32,
        FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM,
        400,
        0,
        0,
        0,
        0,
        0,
    ];
    assert!(render_frame_safe(&src2, &mut dst400, &p400, &mut st400));
    assert_eq!(dst400[(8 * w2 + 30) as usize], pack_rgb(10, 20, 30));
    assert_eq!(dst400[(8 * w2 + 28) as usize], pack_rgb(10, 20, 30));

    // 3. Auto-zoom hold plateau (age=1500 still peak) & zoom-out (age=1625 midpoint, age=1750 base)
    // and second click overriding recorded focus/time.
    let mut st_z = [0u32; STATE_LEN];
    let mut dst_z = vec![0u32; (w2 * h2) as usize];
    let mut ref_z = vec![0u32; (w2 * h2) as usize];
    let mut ref_st = st_z;
    for &(t, px, py, flags) in &[
        (100u32, 20u32, 20u32, FLAG_CLICK | FLAG_AUTO_ZOOM),
        (1600, 20, 20, FLAG_AUTO_ZOOM), // age=1500 -> peak zoom
        (1725, 20, 20, FLAG_AUTO_ZOOM), // age=1625 -> midpoint zoom
        (1850, 20, 20, FLAG_AUTO_ZOOM), // age=1750 -> z=100
        (2000, 40, 44, FLAG_CLICK | FLAG_AUTO_ZOOM), // new click overrides focus
        (2250, 40, 44, FLAG_AUTO_ZOOM), // age=250 on new click -> peak zoom at (40,44)
    ] {
        let p = [w2, h2, t, px, py, flags, 300, 4, 4, bg_top, bg_bot, 50];
        assert!(render_frame_safe(&src2, &mut dst_z, &p, &mut st_z));
        assert!(reference_render_frame(&src2, &mut ref_z, &p, &mut ref_st));
        assert_eq!(st_z, ref_st);
        assert_eq!(dst_z, ref_z);
    }
    assert_eq!(st_z[5], 2000);
    assert_eq!(st_z[6], 40);
    assert_eq!(st_z[7], 44);
}

#[test]
fn suggest_zooms_extremes_and_adjacent_reserved() {
    // 1. Minimum duration = 1, click at t = 0.
    let mut out = [0xDEAD_BEEFu32; 7];
    assert_eq!(suggest_zooms_safe(&[0, 0, 1_000_000], &[], &mut out, 1), Some(1));
    assert_eq!(&out[0..4], &[0, 1, 0, 1_000_000]);
    // Extra elements beyond written regions must remain untouched.
    assert_eq!(&out[4..7], &[0xDEAD_BEEF; 3]);

    // 2. Maximum duration = 86_400_000, click at last valid ms (no overflow in l + 500).
    let mut out_max = [0u32; 4];
    assert_eq!(
        suggest_zooms_safe(&[86_399_999, 42, 99], &[], &mut out_max, 86_400_000),
        Some(1)
    );
    assert_eq!(out_max, [86_398_999, 86_400_000, 42, 99]);

    // 3. Adjacent half-open reserved intervals [0, 1000) and [1001, 2000) leave exact 1ms slot at t=1000,
    // and [1000, 2000), [2000, 3000) are valid disjoint reserved spans.
    let mut out_gap = [0u32; 4];
    assert_eq!(
        suggest_zooms_safe(&[1000, 5, 6], &[0, 1000, 1001, 2000], &mut out_gap, 2000),
        Some(1)
    );
    assert_eq!(out_gap, [1000, 1001, 5, 6]);

    // Adjacent reserved [1000, 2000) and [2000, 3000): click at 2000 conflicts with [2000, 3000).
    let mut out_adj = [0u32; 8];
    assert_eq!(
        suggest_zooms_safe(
            &[2000, 1, 2, 5000, 3, 4],
            &[1000, 2000, 2000, 3000],
            &mut out_adj,
            10_000
        ),
        Some(1)
    );
    assert_eq!(&out_adj[0..4], &[4500, 6000, 3, 4]);

    // 4. Equal-timestamp clicks merge and keep first click's focus.
    let mut out_eq = [0u32; 8];
    assert_eq!(
        suggest_zooms_safe(
            &[3000, 11, 22, 3000, 33, 44],
            &[],
            &mut out_eq,
            10_000
        ),
        Some(1)
    );
    assert_eq!(&out_eq[0..4], &[2500, 4000, 11, 22]);

    // 5. Cluster whose last click lands exactly on reserved start `l == a` conflicts (f < b && l >= a).
    let mut out_edge = [0u32; 8];
    assert_eq!(
        suggest_zooms_safe(
            &[1000, 1, 2, 3000, 3, 4],
            &[3000, 4000],
            &mut out_edge,
            10_000
        ),
        Some(0)
    );
}
