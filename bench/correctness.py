"""双镜正确性与跨引擎交叉验证套件（含独立标量 Oracle、全特性边界与非法参数不可变校验）。"""

from __future__ import annotations

import hashlib
import time
from typing import Any, Dict, List, Optional, Sequence, Tuple

from bench.engine_abi import (
    COLOR_CLICK_RING,
    COLOR_CURSOR_BORDER,
    COLOR_CURSOR_FILL,
    DEFAULT_BG_BOTTOM,
    DEFAULT_BG_TOP,
    FLAG_AUTO_ZOOM,
    FLAG_CLICK,
    FLAG_MANUAL_ZOOM,
    FLAG_SHOW_POINTER,
    EngineLib,
    buffer_sha256,
    buffers_equal,
    build_representative_trace,
    fill_sentinel_buffer,
    find_first_pixel_diff,
    generate_synthetic_frame,
    make_params,
    make_state,
    make_u32_buffer,
    pack_rgba,
    parse_hex_rgb,
)
from bench.oracle import render_frame_oracle


def _fmt_hex(v: int) -> str:
    return f"0x{v & 0xFFFFFFFF:08X}"


def _run_sequence_case(
    name: str,
    w: int,
    h: int,
    params_list: Sequence[Any],
    blood: EngineLib,
    rust: EngineLib,
    check_oracle: bool = True,
    alpha_mode: str = "mixed",
    initial_state: Sequence[int] = (0, 0, 0, 0, 0, 0, 0, 0),
    frame_seed_offset: int = 0,
) -> Dict[str, Any]:
    """在指定参数序列上同步推进 Blood、Rust（及可选标量 Oracle），逐帧比对全部状态与全部像素。"""
    n_pixels = w * h
    dst_b = make_u32_buffer(n_pixels)
    dst_r = make_u32_buffer(n_pixels)
    dst_o = [0] * n_pixels if check_oracle else []

    st_b = make_state(initial_state)
    st_r = make_state(initial_state)
    st_o = [int(v) for v in initial_state]

    rolling_hash = hashlib.sha256()
    frames_checked = 0
    oracle_frames = 0
    pixels_checked = 0

    for idx, params in enumerate(params_list):
        src = generate_synthetic_frame(w, h, idx + frame_seed_offset, alpha_mode=alpha_mode)
        rc_b = blood.call(src, dst_b, params, st_b)
        rc_r = rust.call(src, dst_r, params, st_r)

        if rc_b != 1 or rc_r != 1:
            return {
                "name": name,
                "pass": False,
                "dims": [w, h],
                "frames": frames_checked,
                "oracle_frames": oracle_frames,
                "pixels": pixels_checked,
                "error": f"frame={idx}: 返回码异常 blood={rc_b}, rust={rc_r}, expected=1",
            }

        sb_list = [int(x) for x in st_b]
        sr_list = [int(x) for x in st_r]
        if sb_list != sr_list:
            return {
                "name": name,
                "pass": False,
                "dims": [w, h],
                "frames": frames_checked,
                "oracle_frames": oracle_frames,
                "pixels": pixels_checked,
                "error": f"frame={idx}: Blood 与 Rust 状态不一致 blood={sb_list}, rust={sr_list}",
            }

        if not buffers_equal(dst_b, dst_r):
            pidx, px, py, vb, vr = find_first_pixel_diff(dst_b, dst_r, w)
            return {
                "name": name,
                "pass": False,
                "dims": [w, h],
                "frames": frames_checked,
                "oracle_frames": oracle_frames,
                "pixels": pixels_checked,
                "error": (
                    f"frame={idx}: Blood 与 Rust 像素不一致 @ ({px},{py}) idx={pidx}: "
                    f"blood={_fmt_hex(vb)}, rust={_fmt_hex(vr)}"
                ),
            }

        if check_oracle:
            src_list = list(src)
            p_list = [int(x) for x in params]
            rc_o = render_frame_oracle(
                src_list, n_pixels, dst_o, n_pixels, p_list, len(p_list), st_o, len(st_o)
            )
            if rc_o != 1:
                return {
                    "name": name,
                    "pass": False,
                    "dims": [w, h],
                    "frames": frames_checked,
                    "oracle_frames": oracle_frames,
                    "pixels": pixels_checked,
                    "error": f"frame={idx}: Oracle 返回 {rc_o} (expected 1)",
                }
            if sb_list != st_o:
                return {
                    "name": name,
                    "pass": False,
                    "dims": [w, h],
                    "frames": frames_checked,
                    "oracle_frames": oracle_frames,
                    "pixels": pixels_checked,
                    "error": (
                        f"frame={idx}: 双引擎状态与 Oracle 契约不一致 "
                        f"engines={sb_list}, oracle={st_o}"
                    ),
                }
            # 对比每个像素与标量 Oracle
            for pidx in range(n_pixels):
                ve = int(dst_b[pidx])
                vo = int(dst_o[pidx])
                if ve != vo:
                    px, py = pidx % w, pidx // w
                    return {
                        "name": name,
                        "pass": False,
                        "dims": [w, h],
                        "frames": frames_checked,
                        "oracle_frames": oracle_frames,
                        "pixels": pixels_checked,
                        "error": (
                            f"frame={idx}: 像素与 Oracle 契约不一致 @ ({px},{py}) idx={pidx}: "
                            f"engines={_fmt_hex(ve)}, oracle={_fmt_hex(vo)}"
                        ),
                    }
            oracle_frames += 1

        rolling_hash.update(memoryview(dst_b).cast("B"))
        for v in sb_list:
            rolling_hash.update(v.to_bytes(4, "little"))
        frames_checked += 1
        pixels_checked += n_pixels

    return {
        "name": name,
        "pass": True,
        "dims": [w, h],
        "frames": frames_checked,
        "oracle_frames": oracle_frames,
        "pixels": pixels_checked,
        "final_state": [int(x) for x in st_b],
        "checksum_sha256": rolling_hash.hexdigest(),
    }


def _run_golden_pixel_checks(blood: EngineLib, rust: EngineLib) -> Dict[str, Any]:
    """显式校验契约中的已知精确像素与状态真值（不依赖 Oracle 自身）。"""
    w, h = 64, 48
    n_pixels = w * h
    src = make_u32_buffer(n_pixels)
    # 填充已知源像素（带故意设定的非 255 alpha=0x37），R=x*3, G=y*4, B=(x+y)&255
    for y in range(h):
        for x in range(w):
            src[y * w + x] = pack_rgba((x * 3) & 0xFF, (y * 4) & 0xFF, (x + y) & 0xFF, 0x37)

    top_c = parse_hex_rgb("#4080C0", a=0x11)  # 故意设置非 0xFF alpha 测试忽略输入 alpha
    bot_c = parse_hex_rgb("#102030", a=0x00)
    # Frame 0: 点击在 (32, 24), pad=8, r=5, show_pointer=1, click=1, auto_zoom=1, zoom=200
    params = make_params(
        w=w,
        h=h,
        time_ms=100,
        pointer_x=32,
        pointer_y=24,
        flags=FLAG_SHOW_POINTER | FLAG_CLICK | FLAG_AUTO_ZOOM,
        zoom_percent=200,
        padding_px=8,
        radius_px=5,
        bg_top=top_c,
        bg_bottom=bot_c,
        smoothing_percent=70,
    )
    dst_b = make_u32_buffer(n_pixels)
    dst_r = make_u32_buffer(n_pixels)
    st_b = make_state()
    st_r = make_state()

    rc_b = blood.call(src, dst_b, params, st_b)
    rc_r = rust.call(src, dst_r, params, st_r)
    if rc_b != 1 or rc_r != 1:
        return {"name": "golden_known_values", "pass": False, "error": f"rc blood={rc_b}, rust={rc_r}"}

    # 预期状态: 首帧平滑=raw*256, 点击记录 RAW 坐标
    expected_state = [1, 100, 32 * 256, 24 * 256, 1, 100, 32, 24]
    if [int(x) for x in st_b] != expected_state or [int(x) for x in st_r] != expected_state:
        return {
            "name": "golden_known_values",
            "pass": False,
            "error": f"状态不符 expected={expected_state}, blood={[int(x) for x in st_b]}, rust={[int(x) for x in st_r]}",
        }
    if not buffers_equal(dst_b, dst_r):
        return {"name": "golden_known_values", "pass": False, "error": "Blood 与 Rust 像素不一致"}

    # 已知精确像素点检查：
    # 1) (0, 0) 外框顶部：精确等于 top_c（且 alpha=255）
    exp_top = pack_rgba(0x40, 0x80, 0xC0, 0xFF)
    # 2) (63, 47) 外框底部：精确等于 bot_c（且 alpha=255）
    exp_bot = pack_rgba(0x10, 0x20, 0x30, 0xFF)
    # 3) 内矩形精确勾股圆角边界：pad=8, r=5, 内矩形左上角 (8,8) -> dx=5,dy=5 (50>25 渐变);
    #    (10, 9): x-pad=2 -> dx=3, y-pad=1 -> dy=4, dx^2+dy^2=9+16=25 <= 25 -> 必须是源图像素！
    #    (9, 9): dx=4, dy=4, 16+16=32 > 25 -> 必须是渐变像素！
    #    此时 age=0 => z=100 => C_w=64, C_h=48, O=0, I_w=48, I_h=32
    #    对 (10, 9): sx = 0 + (2*64)//48 = 2, sy = 0 + (1*48)//32 = 1
    exp_pythag_inside = pack_rgba((2 * 3) & 0xFF, (1 * 4) & 0xFF, (2 + 1) & 0xFF, 0xFF)
    y9_r = (0x40 * (47 - 9) + 0x10 * 9) // 47
    y9_g = (0x80 * (47 - 9) + 0x20 * 9) // 47
    y9_b = (0xC0 * (47 - 9) + 0x30 * 9) // 47
    exp_y9_grad = pack_rgba(y9_r, y9_g, y9_b, 0xFF)

    # 4) 光标中心与外框：focus=(32,24), O=(0,0), I=(48,32), C=(64,48)
    #    proj_x = 8 + (32*48)//64 = 32, proj_y = 8 + (24*32)//48 = 24
    #    (32, 24): d2=0 <= 36 -> 白色 #FFFFFF
    #    (32 + 7, 24) = (39, 24): d2=49, 36<49<=64 -> 边框 #182335
    #    (32 + 9, 24) = (41, 24): age=0 => R=10, (R-2)^2=64 <= 81 <= 100 -> 橙色点击环 #FFAC44!
    checks = [
        ("top_gradient_(0,0)", 0, 0, exp_top),
        ("bottom_gradient_(63,47)", 63, 47, exp_bot),
        ("corner_outside_(9,9)", 9, 9, exp_y9_grad),
        ("pythagorean_boundary_inside_(10,9)", 10, 9, exp_pythag_inside),
        ("cursor_center_(32,24)", 32, 24, COLOR_CURSOR_FILL),
        ("cursor_border_(39,24)", 39, 24, COLOR_CURSOR_BORDER),
        ("click_ring_(41,24)", 41, 24, COLOR_CLICK_RING),
    ]
    for label, cx, cy, exp_px in checks:
        got = int(dst_b[cy * w + cx])
        if got != exp_px:
            return {
                "name": "golden_known_values",
                "pass": False,
                "error": f"{label} @ ({cx},{cy}): expected={_fmt_hex(exp_px)}, got={_fmt_hex(got)}",
            }

    # 全帧 alpha 必须全部为 0xFF
    for i in range(n_pixels):
        if (int(dst_b[i]) >> 24) != 0xFF:
            return {
                "name": "golden_known_values",
                "pass": False,
                "error": f"输出像素 alpha 非 255 @ idx={i}: {_fmt_hex(int(dst_b[i]))}",
            }

    return {
        "name": "golden_known_values",
        "pass": True,
        "dims": [w, h],
        "frames": 1,
        "oracle_frames": 0,
        "pixels": n_pixels,
        "checks_verified": len(checks),
        "checksum_sha256": buffer_sha256(dst_b),
    }


def _run_invalid_args_suite(blood: EngineLib, rust: EngineLib) -> Dict[str, Any]:
    """测试全部契约非法参数、非法缓冲长度与非法状态，并验证零改写（dst 与 state 均不变）。"""
    # 默认有效基准：32x32
    w_def, h_def = 32, 32
    n_def = w_def * h_def
    src_def = generate_synthetic_frame(w_def, h_def, 7, alpha_mode="mixed")

    def base_params(w: int = w_def, h: int = h_def, **overrides: int) -> Any:
        kw = {
            "w": w,
            "h": h,
            "time_ms": 500,
            "pointer_x": 10,
            "pointer_y": 10,
            "flags": FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM,
            "zoom_percent": 175,
            "padding_px": 4,
            "radius_px": 4,
            "bg_top": DEFAULT_BG_TOP,
            "bg_bottom": DEFAULT_BG_BOTTOM,
            "smoothing_percent": 65,
        }
        kw.update(overrides)
        return make_params(**kw)

    valid_init_state = (1, 500, 10 * 256, 10 * 256, 1, 200, 10, 10)

    # 非方形缓冲 64x20（min(w,h)//4 == 5，用于捕获误用 w//4 校验 padding/radius 的缺陷）
    w_ns, h_ns = 64, 20
    n_ns = w_ns * h_ns
    src_ns = generate_synthetic_frame(w_ns, h_ns, 3, alpha_mode="mixed")

    # (case_name, src, src_n, dst_len, dst_n, params, params_n, state_vals, state_n)
    cases: List[Tuple[str, Any, int, int, int, Any, int, Sequence[int], int]] = [
        # 长度非法
        ("params_n_0", src_def, n_def, n_def, n_def, base_params(), 0, (0,) * 8, 8),
        ("params_n_11", src_def, n_def, n_def, n_def, base_params(), 11, (0,) * 8, 8),
        ("params_n_13", src_def, n_def, n_def, n_def, make_u32_buffer(13), 13, (0,) * 8, 8),
        ("state_n_0", src_def, n_def, n_def, n_def, base_params(), 12, (0,) * 8, 0),
        ("state_n_7", src_def, n_def, n_def, n_def, base_params(), 12, (0,) * 8, 7),
        ("state_n_9", src_def, n_def, n_def, n_def, base_params(), 12, (0,) * 9, 9),
        ("src_n_short", src_def, n_def - 1, n_def, n_def, base_params(), 12, (0,) * 8, 8),
        ("src_n_long", make_u32_buffer(n_def + 1), n_def + 1, n_def, n_def, base_params(), 12, (0,) * 8, 8),
        ("dst_n_short", src_def, n_def, n_def, n_def - 1, base_params(), 12, (0,) * 8, 8),
        ("dst_n_long", src_def, n_def, n_def + 1, n_def + 1, base_params(), 12, (0,) * 8, 8),
        # 尺寸边界与 32 位乘法回绕陷阱
        ("w_zero", src_def, 0, n_def, 0, base_params(w=0, pointer_x=0), 12, (0,) * 8, 8),
        ("w_15", src_def, 15 * 32, n_def, 15 * 32, base_params(w=15), 12, (0,) * 8, 8),
        ("w_8193", src_def, n_def, n_def, n_def, base_params(w=8193), 12, (0,) * 8, 8),
        ("h_15", src_def, 32 * 15, n_def, 32 * 15, base_params(h=15), 12, (0,) * 8, 8),
        ("h_8193", src_def, n_def, n_def, n_def, base_params(h=8193), 12, (0,) * 8, 8),
        ("wh_u32_wrap_65536", src_def, 0, n_def, 0, base_params(w=65536, h=65536), 12, (0,) * 8, 8),
        # 时间与指针越界（含隐藏指针时仍须校验）
        ("time_gt_24h", src_def, n_def, n_def, n_def, base_params(time_ms=86_400_001), 12, (0,) * 8, 8),
        ("pointer_x_eq_w_hidden", src_def, n_def, n_def, n_def, base_params(pointer_x=w_def, flags=0), 12, (0,) * 8, 8),
        ("pointer_y_eq_h_hidden", src_def, n_def, n_def, n_def, base_params(pointer_y=h_def, flags=0), 12, (0,) * 8, 8),
        # flags / zoom / padding / radius / smoothing 越界
        ("flags_16", src_def, n_def, n_def, n_def, base_params(flags=16), 12, (0,) * 8, 8),
        ("flags_max_u32", src_def, n_def, n_def, n_def, base_params(flags=0xFFFFFFFF), 12, (0,) * 8, 8),
        ("zoom_99", src_def, n_def, n_def, n_def, base_params(zoom_percent=99), 12, (0,) * 8, 8),
        ("zoom_401", src_def, n_def, n_def, n_def, base_params(zoom_percent=401), 12, (0,) * 8, 8),
        ("pad_gt_quarter_sq", src_def, n_def, n_def, n_def, base_params(padding_px=9), 12, (0,) * 8, 8),
        ("radius_gt_quarter_sq", src_def, n_def, n_def, n_def, base_params(radius_px=9), 12, (0,) * 8, 8),
        (
            "pad_gt_min_dim_quarter_rect",
            src_ns,
            n_ns,
            n_ns,
            n_ns,
            base_params(w=w_ns, h=h_ns, padding_px=6, radius_px=0),
            12,
            (0,) * 8,
            8,
        ),
        (
            "radius_gt_min_dim_quarter_rect",
            src_ns,
            n_ns,
            n_ns,
            n_ns,
            base_params(w=w_ns, h=h_ns, padding_px=0, radius_px=6),
            12,
            (0,) * 8,
            8,
        ),
        ("smoothing_96", src_def, n_def, n_def, n_def, base_params(smoothing_percent=96), 12, (0,) * 8, 8),
        # 非法状态字段
        ("state_init_nonbool", src_def, n_def, n_def, n_def, base_params(), 12, (2, 0, 0, 0, 0, 0, 0, 0), 8),
        (
            "state_clicked_nonbool",
            src_def,
            n_def,
            n_def,
            n_def,
            base_params(),
            12,
            (1, 500, 0, 0, 2, 0, 0, 0),
            8,
        ),
        (
            "state_prev_t_gt_t",
            src_def,
            n_def,
            n_def,
            n_def,
            base_params(time_ms=499),
            12,
            valid_init_state,
            8,
        ),
        (
            "state_smooth_x_oob",
            src_def,
            n_def,
            n_def,
            n_def,
            base_params(),
            12,
            (1, 500, (w_def - 1) * 256 + 1, 0, 0, 0, 0, 0),
            8,
        ),
        (
            "state_smooth_y_oob",
            src_def,
            n_def,
            n_def,
            n_def,
            base_params(),
            12,
            (1, 500, 0, (h_def - 1) * 256 + 1, 0, 0, 0, 0),
            8,
        ),
        (
            "state_click_time_gt_prev_t",
            src_def,
            n_def,
            n_def,
            n_def,
            base_params(time_ms=600),
            12,
            (1, 500, 0, 0, 1, 501, 5, 5),
            8,
        ),
        (
            "state_focus_x_oob",
            src_def,
            n_def,
            n_def,
            n_def,
            base_params(),
            12,
            (1, 500, 0, 0, 1, 200, w_def, 5),
            8,
        ),
        (
            "state_focus_y_oob",
            src_def,
            n_def,
            n_def,
            n_def,
            base_params(),
            12,
            (1, 500, 0, 0, 1, 200, 5, h_def),
            8,
        ),
    ]

    failures: List[str] = []
    for cname, src, src_n, dst_len, dst_n, params, params_n, st_vals, st_n in cases:
        sentinel = fill_sentinel_buffer(dst_len)
        dst_b = fill_sentinel_buffer(dst_len)
        dst_r = fill_sentinel_buffer(dst_len)
        st_b = make_state(st_vals)
        st_r = make_state(st_vals)
        st_o = [int(v) for v in st_vals]
        dst_o = list(sentinel)

        rc_o = render_frame_oracle(
            list(src), src_n, dst_o, dst_n, [int(x) for x in params], params_n, st_o, st_n
        )
        rc_b = blood.call(src, dst_b, params, st_b, src_n=src_n, dst_n=dst_n, params_n=params_n, state_n=st_n)
        rc_r = rust.call(src, dst_r, params, st_r, src_n=src_n, dst_n=dst_n, params_n=params_n, state_n=st_n)

        if rc_o != 0 or rc_b != 0 or rc_r != 0:
            failures.append(f"{cname}: 期望返回 0，实测 oracle={rc_o}, blood={rc_b}, rust={rc_r}")
            continue
        if not buffers_equal(dst_b, sentinel):
            failures.append(f"{cname}: Blood 在非法调用后改写了 dst")
        if not buffers_equal(dst_r, sentinel):
            failures.append(f"{cname}: Rust 在非法调用后改写了 dst")
        if [int(x) for x in st_b] != [int(v) for v in st_vals]:
            failures.append(f"{cname}: Blood 在非法调用后改写了 state")
        if [int(x) for x in st_r] != [int(v) for v in st_vals]:
            failures.append(f"{cname}: Rust 在非法调用后改写了 state")

    return {
        "name": "invalid_args_and_immutability",
        "pass": len(failures) == 0,
        "cases_total": len(cases),
        "cases_passed": len(cases) - len(failures),
        "failures": failures,
    }


def run_correctness_suite(
    blood: EngineLib,
    rust: EngineLib,
    quick: bool = False,
) -> Dict[str, Any]:
    """执行全部正确性测试（Oracle 逐像素验证 + 多分辨率交叉验证 + 非法参数不可变校验）。"""
    t0 = time.perf_counter()
    suites: List[Dict[str, Any]] = []

    # 1. 最小 16x16 尺寸、alpha 剥离、最大 pad/radius
    suites.append(
        _run_sequence_case(
            name="oracle_min_16x16_alpha_and_max_pr",
            w=16,
            h=16,
            params_list=[
                make_params(16, 16, 0, 0, 0, 0, 100, 0, 0, parse_hex_rgb("#FF2040", 0x00), parse_hex_rgb("#1040FF", 0x55), 0),
                make_params(16, 16, 16, 15, 15, FLAG_SHOW_POINTER | FLAG_CLICK | FLAG_AUTO_ZOOM, 400, 4, 4, DEFAULT_BG_TOP, DEFAULT_BG_BOTTOM, 65),
                make_params(16, 16, 266, 8, 8, FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM, 400, 4, 4, DEFAULT_BG_TOP, DEFAULT_BG_BOTTOM, 95),
                make_params(16, 16, 400, 1, 14, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM, 250, 4, 4, DEFAULT_BG_TOP, DEFAULT_BG_BOTTOM, 50),
            ],
            blood=blood,
            rust=rust,
            check_oracle=True,
            alpha_mode="mixed",
        )
    )

    # 2. 全部 16 种 flags 组合（0..15）
    flags_params = []
    for f in range(16):
        flags_params.append(
            make_params(
                48,
                36,
                100 + f * 35,
                (f * 7 + 5) % 48,
                (f * 5 + 4) % 36,
                f,
                200,
                6,
                5,
                DEFAULT_BG_TOP,
                DEFAULT_BG_BOTTOM,
                65,
            )
        )
    suites.append(
        _run_sequence_case(
            name="oracle_all_16_flags",
            w=48,
            h=36,
            params_list=flags_params,
            blood=blood,
            rust=rust,
            check_oracle=True,
            alpha_mode="mixed",
            frame_seed_offset=10,
        )
    )

    # 3. 首帧点击 + 平滑四舍五入（+50//100）+ 边界 smoothing=0/50/65/95
    suites.append(
        _run_sequence_case(
            name="oracle_first_frame_click_and_smoothing",
            w=40,
            h=30,
            params_list=[
                make_params(40, 30, 100, 5, 6, FLAG_SHOW_POINTER | FLAG_CLICK | FLAG_AUTO_ZOOM, 175, 4, 3, smoothing_percent=95),
                make_params(40, 30, 100, 39, 29, FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM, 175, 4, 3, smoothing_percent=65),
                make_params(40, 30, 133, 0, 0, FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM, 175, 4, 3, smoothing_percent=50),
                make_params(40, 30, 166, 20, 15, FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM, 175, 4, 3, smoothing_percent=95),
                make_params(40, 30, 200, 38, 28, FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM, 175, 4, 3, smoothing_percent=0),
            ],
            blood=blood,
            rust=rust,
            check_oracle=True,
            frame_seed_offset=30,
        )
    )

    # 4. 自动缩放全曲线 + u32 溢出陷阱（zoom=400, 375）+ 点击圆环 399 vs 400 + 重点击 + 24h 上限
    key_ages = [0, 15, 16, 125, 200, 249, 250, 251, 399, 400, 1000, 1500, 1501, 1625, 1749, 1750, 2000]
    if quick:
        key_ages = [0, 125, 250, 399, 400, 1500, 1625, 1750]
    zoom_params = []
    for idx, age in enumerate(key_ages):
        t = 1000 + age
        fl = FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM | (FLAG_CLICK if idx == 0 else 0)
        zoom_params.append(
            make_params(64, 48, t, (20 + idx * 3) % 64, (14 + idx * 2) % 48, fl, 400, 8, 6, smoothing_percent=65)
        )
    # 重点击打断动画 + 375% 缩放 + 最大 24 小时时间戳
    zoom_params.append(make_params(64, 48, 3200, 50, 35, FLAG_SHOW_POINTER | FLAG_CLICK | FLAG_AUTO_ZOOM, 375, 8, 6, smoothing_percent=65))
    zoom_params.append(make_params(64, 48, 3450, 48, 33, FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM, 375, 8, 6, smoothing_percent=65))
    zoom_params.append(make_params(64, 48, 86_400_000, 10, 10, FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM, 400, 8, 6, smoothing_percent=65))
    suites.append(
        _run_sequence_case(
            name="oracle_auto_zoom_curve_and_u32_overflow",
            w=64,
            h=48,
            params_list=zoom_params,
            blood=blood,
            rust=rust,
            check_oracle=True,
            frame_seed_offset=50,
        )
    )

    # 5. 圆角勾股边界 (3,4,5) / (6,8,10) / (5,12,13)、零留白圆角、奇宽奇高与高对比渐变
    suites.append(
        _run_sequence_case(
            name="oracle_corners_pythagorean_and_zero_pad",
            w=60,
            h=56,
            params_list=[
                make_params(60, 56, 0, 30, 28, 0, 100, 0, 5, parse_hex_rgb("#FF0080"), parse_hex_rgb("#00FF40"), 0),
                make_params(60, 56, 33, 30, 28, 0, 100, 14, 13, parse_hex_rgb("#FF0080"), parse_hex_rgb("#00FF40"), 0),
                make_params(60, 56, 66, 10, 10, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM, 175, 10, 10, parse_hex_rgb("#123456"), parse_hex_rgb("#FEDCBA"), 65),
            ],
            blood=blood,
            rust=rust,
            check_oracle=True,
            frame_seed_offset=80,
        )
    )
    suites.append(
        _run_sequence_case(
            name="oracle_odd_dims_37x29",
            w=37,
            h=29,
            params_list=build_representative_trace(37, 29, 6, zoom_percent=225, padding_px=7, radius_px=5),
            blood=blood,
            rust=rust,
            check_oracle=True,
            frame_seed_offset=90,
        )
    )

    # 6. 有符号数学向下取整投影（q < O 且非整除）+ 四角裁剪原点 clamp + 叠加层跨留白出框裁剪
    #    w=64, h=64, pad=12, zoom=200 => C=32, I=40;
    #    若 focus=(32,32) => O=(16,16)，当平滑光标在 (15,15) 时 q-O=-1，(-1)*40/32 = -1.25:
    #    数学 floor = -2 => proj = 10；错误截断向零 = -1 => proj = 11，直接暴露像素级差异！
    suites.append(
        _run_sequence_case(
            name="oracle_signed_floor_and_edge_clipping",
            w=64,
            h=64,
            params_list=[
                # 点击在 (32, 32)，建立自动缩放焦点 O=(16, 16)
                make_params(64, 64, 0, 32, 32, FLAG_SHOW_POINTER | FLAG_CLICK | FLAG_AUTO_ZOOM, 200, 12, 4, smoothing_percent=0),
                # age=250 => z=200, O=(16, 16), 原始光标移到 (15, 15) => q-O=-1, (-40)//32 = -2 (floor) vs -1 (trunc)!
                make_params(64, 64, 250, 15, 15, FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM, 200, 12, 4, smoothing_percent=0),
                # age=300 => 光标移到 (13, 14) => q-O=-3,-2，投影进入 padding 留白区，叠加层画在渐变之上
                make_params(64, 64, 300, 13, 14, FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM, 200, 12, 4, smoothing_percent=0),
                # 光标在 (0, 0) 而焦点在 (63, 63) 手动 300% 缩放：光标完全在画面外，只测试负坐标裁切安全
                make_params(64, 64, 350, 63, 63, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM, 300, 12, 4, smoothing_percent=95),
                # 手动聚焦左上角 (0, 0) 与右下角 (63, 63)，点击环/光标部分露出画面边缘
                make_params(64, 64, 380, 0, 0, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM, 300, 0, 0, smoothing_percent=0),
                make_params(64, 64, 410, 63, 63, FLAG_SHOW_POINTER | FLAG_MANUAL_ZOOM, 300, 0, 0, smoothing_percent=0),
            ],
            blood=blood,
            rust=rust,
            check_oracle=True,
            frame_seed_offset=110,
        )
    )

    # 7. 手算真值黄金用例
    suites.append(_run_golden_pixel_checks(blood, rust))

    # 8. 真实/多分辨率 Blood vs Rust 全像素逐帧交叉验证（跳过慢速 Python 标量循环，直接比对双引擎全像素与全状态）
    if quick:
        multi_res_specs = [
            ("cross_320x180", 320, 180, 6, 16, 10),
            ("cross_1920x1080", 1920, 1080, 4, 32, 20),
        ]
    else:
        multi_res_specs = [
            ("cross_17x19_odd", 17, 19, 8, 4, 3),
            ("cross_320x180", 320, 180, 12, 16, 10),
            ("cross_640x480", 640, 480, 10, 24, 16),
            ("cross_1280x720", 1280, 720, 10, 28, 18),
            ("cross_1920x1080", 1920, 1080, 10, 32, 20),
            ("cross_1080x1920_portrait", 1080, 1920, 6, 32, 20),
            ("cross_2048x512_ultrawide", 2048, 512, 6, 24, 16),
            ("cross_3840x2160_4k", 3840, 2160, 4, 64, 40),
        ]
    for s_idx, (cname, cw, ch, n_f, pad, rad) in enumerate(multi_res_specs):
        trace = build_representative_trace(cw, ch, n_f, padding_px=pad, radius_px=rad)
        suites.append(
            _run_sequence_case(
                name=cname,
                w=cw,
                h=ch,
                params_list=trace,
                blood=blood,
                rust=rust,
                check_oracle=(cw * ch <= 4096),
                alpha_mode="mixed",
                frame_seed_offset=200 + s_idx * 20,
            )
        )

    # 9. 全量非法参数、非法状态与零改写校验
    invalid_res = _run_invalid_args_suite(blood, rust)
    suites.append(invalid_res)

    # 汇总统计与组合校验哈希
    elapsed_s = round(time.perf_counter() - t0, 4)
    cases_total = len(suites)
    cases_passed = sum(1 for s in suites if s.get("pass"))
    cases_failed = cases_total - cases_passed
    frames_verified = sum(int(s.get("frames", 0)) for s in suites)
    oracle_frames_verified = sum(int(s.get("oracle_frames", 0)) for s in suites)
    pixels_verified = sum(int(s.get("pixels", 0)) for s in suites)
    invalid_cases_verified = int(invalid_res.get("cases_total", 0))

    agg_hash = hashlib.sha256()
    for s in suites:
        cs = s.get("checksum_sha256")
        if cs:
            agg_hash.update(cs.encode("ascii"))

    return {
        "pass": cases_failed == 0,
        "cases_total": cases_total,
        "cases_passed": cases_passed,
        "cases_failed": cases_failed,
        "frames_verified": frames_verified,
        "oracle_frames_verified": oracle_frames_verified,
        "pixels_verified": pixels_verified,
        "invalid_cases_verified": invalid_cases_verified,
        "aggregate_checksum_sha256": agg_hash.hexdigest(),
        "elapsed_s": elapsed_s,
        "suites": suites,
    }
