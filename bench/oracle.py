"""严格按 docs/engine.md 实现的独立纯 Python 标量参考 Oracle。

用途：
- 作为独立第三参考实现，在小/中尺寸场景上逐像素、逐状态验证 Blood 与 Rust 双引擎；
- 不追求吞吐优化，严格逐条转写契约数学定义（整数向下截断、投影有符号向下取整、先验校验后改写）。
"""

from __future__ import annotations

from typing import MutableSequence, Sequence

PARAMS_LEN = 12
STATE_LEN = 8
MAX_DIM = 8192
MIN_DIM = 16
MAX_TIME_MS = 86_400_000

COLOR_CLICK_RING = 0xFF | (0xAC << 8) | (0x44 << 16) | (0xFF << 24)
COLOR_CURSOR_FILL = 0xFF | (0xFF << 8) | (0xFF << 16) | (0xFF << 24)
COLOR_CURSOR_BORDER = 0x18 | (0x23 << 8) | (0x35 << 16) | (0xFF << 24)


def _clamp(val: int, lo: int, hi: int) -> int:
    if val < lo:
        return lo
    if val > hi:
        return hi
    return val


def render_frame_oracle(
    src: Sequence[int],
    src_n: int,
    dst: MutableSequence[int],
    dst_n: int,
    params: Sequence[int],
    params_n: int,
    state: MutableSequence[int],
    state_n: int,
) -> int:
    """标量参考实现：严格先校验后写状态与像素，成功返回 1，非法返回 0。"""
    # 1. 校验参数与状态长度
    if params_n != PARAMS_LEN or state_n != STATE_LEN:
        return 0
    if len(params) < PARAMS_LEN or len(state) < STATE_LEN:
        return 0

    w = int(params[0])
    h = int(params[1])
    time_ms = int(params[2])
    pointer_x = int(params[3])
    pointer_y = int(params[4])
    flags = int(params[5])
    zoom_percent = int(params[6])
    pad = int(params[7])
    radius = int(params[8])
    bg_top = int(params[9])
    bg_bottom = int(params[10])
    smoothing = int(params[11])

    # 2. 校验参数范围（先验维度，避免 32 位乘法溢出）
    if w < MIN_DIM or w > MAX_DIM or h < MIN_DIM or h > MAX_DIM:
        return 0
    n_pixels = w * h
    if src_n != n_pixels or dst_n != n_pixels:
        return 0
    if len(src) < n_pixels or len(dst) < n_pixels:
        return 0
    if time_ms < 0 or time_ms > MAX_TIME_MS:
        return 0
    if pointer_x < 0 or pointer_x >= w or pointer_y < 0 or pointer_y >= h:
        return 0
    if flags < 0 or flags > 15:
        return 0
    if zoom_percent < 100 or zoom_percent > 400:
        return 0
    max_pr = min(w, h) // 4
    if pad < 0 or pad > max_pr:
        return 0
    if radius < 0 or radius > max_pr:
        return 0
    if smoothing < 0 or smoothing > 95:
        return 0

    # 3. 校验 state 合法性（任何非法均不得改动 state 与 dst）
    s_init = int(state[0])
    s_prev_t = int(state[1])
    s_smooth_x = int(state[2])
    s_smooth_y = int(state[3])
    s_clicked = int(state[4])
    s_click_time = int(state[5])
    s_focus_x = int(state[6])
    s_focus_y = int(state[7])

    if s_init not in (0, 1) or s_clicked not in (0, 1):
        return 0
    if s_prev_t > time_ms:
        return 0
    if s_smooth_x > (w - 1) * 256 or s_smooth_y > (h - 1) * 256:
        return 0
    if s_click_time > s_prev_t:
        return 0
    if s_focus_x >= w or s_focus_y >= h:
        return 0

    # 4. 更新状态（校验全部通过后才执行）
    show_pointer = (flags & 1) != 0
    click_this_frame = (flags & 2) != 0
    enable_auto_zoom = (flags & 4) != 0
    manual_zoom_now = (flags & 8) != 0

    if s_init == 0:
        new_smooth_x = pointer_x * 256
        new_smooth_y = pointer_y * 256
    else:
        new_smooth_x = (s_smooth_x * smoothing + pointer_x * 256 * (100 - smoothing) + 50) // 100
        new_smooth_y = (s_smooth_y * smoothing + pointer_y * 256 * (100 - smoothing) + 50) // 100

    if click_this_frame:
        new_clicked = 1
        new_click_time = time_ms
        new_focus_x = pointer_x
        new_focus_y = pointer_y
    else:
        new_clicked = s_clicked
        new_click_time = s_click_time
        new_focus_x = s_focus_x
        new_focus_y = s_focus_y

    state[0] = 1
    state[1] = time_ms
    state[2] = new_smooth_x
    state[3] = new_smooth_y
    state[4] = new_clicked
    state[5] = new_click_time
    state[6] = new_focus_x
    state[7] = new_focus_y

    # 5. 计算缩放倍率与裁切窗口
    if manual_zoom_now:
        z = zoom_percent
        zoom_fx = pointer_x
        zoom_fy = pointer_y
    elif enable_auto_zoom and new_clicked == 1:
        age = time_ms - new_click_time
        a = min(age, 250, max(0, 1750 - age))
        z = 100 + ((zoom_percent - 100) * a * a * (750 - 2 * a)) // 15_625_000
        zoom_fx = new_focus_x
        zoom_fy = new_focus_y
    else:
        z = 100
        zoom_fx = 0
        zoom_fy = 0

    crop_w = (w * 100) // z
    crop_h = (h * 100) // z
    orig_x = _clamp(zoom_fx - (crop_w // 2), 0, w - crop_w)
    orig_y = _clamp(zoom_fy - (crop_h // 2), 0, h - crop_h)
    inner_w = w - 2 * pad
    inner_h = h - 2 * pad

    # 6. 逐像素合成：外框纵向渐变 + 内矩形圆角最近邻采样（输入 alpha 忽略，输出全不透明）
    top_r = bg_top & 0xFF
    top_g = (bg_top >> 8) & 0xFF
    top_b = (bg_top >> 16) & 0xFF
    bot_r = bg_bottom & 0xFF
    bot_g = (bg_bottom >> 8) & 0xFF
    bot_b = (bg_bottom >> 16) & 0xFF
    h_m1 = h - 1
    r_sq = radius * radius

    for y in range(h):
        bg_r = (top_r * (h_m1 - y) + bot_r * y) // h_m1
        bg_g = (top_g * (h_m1 - y) + bot_g * y) // h_m1
        bg_b = (top_b * (h_m1 - y) + bot_b * y) // h_m1
        bg_px = bg_r | (bg_g << 8) | (bg_b << 16) | (0xFF << 24)

        in_y = (y >= pad) and (y < h - pad)
        if in_y:
            dy = max(0, radius - min(y - pad, h - 1 - pad - y))
            sy = orig_y + ((y - pad) * crop_h) // inner_h
            sy_row = sy * w
        else:
            dy = 0
            sy_row = 0

        dst_row = y * w
        for x in range(w):
            if in_y and (x >= pad) and (x < w - pad):
                dx = max(0, radius - min(x - pad, w - 1 - pad - x))
                if dx * dx + dy * dy > r_sq:
                    dst[dst_row + x] = bg_px
                else:
                    sx = orig_x + ((x - pad) * crop_w) // inner_w
                    dst[dst_row + x] = (int(src[sy_row + sx]) & 0x00FFFFFF) | 0xFF000000
            else:
                dst[dst_row + x] = bg_px

    # 7. 叠加层（仅在 show_pointer 时绘制，裁剪到整幅输出帧而非内矩形）
    if show_pointer:
        # 7a. 点击扩散圆环（age < 400）
        if new_clicked == 1:
            ring_age = time_ms - new_click_time
            if ring_age < 400:
                # Python 整除 // 对负数为严格数学向下取整
                ring_cx = pad + ((new_focus_x - orig_x) * inner_w) // crop_w
                ring_cy = pad + ((new_focus_y - orig_y) * inner_h) // crop_h
                ring_r = 10 + ring_age // 16
                r_in_sq = (ring_r - 2) * (ring_r - 2)
                r_out_sq = ring_r * ring_r

                y0 = max(0, ring_cy - ring_r)
                y1 = min(h - 1, ring_cy + ring_r)
                x0 = max(0, ring_cx - ring_r)
                x1 = min(w - 1, ring_cx + ring_r)
                for y in range(y0, y1 + 1):
                    dy = y - ring_cy
                    dy2 = dy * dy
                    row_off = y * w
                    for x in range(x0, x1 + 1):
                        dx = x - ring_cx
                        d2 = dx * dx + dy2
                        if r_in_sq <= d2 <= r_out_sq:
                            dst[row_off + x] = COLOR_CLICK_RING

        # 7b. 平滑光标（绘制在圆环之后，重叠时覆盖圆环）
        cur_src_x = new_smooth_x // 256
        cur_src_y = new_smooth_y // 256
        cur_cx = pad + ((cur_src_x - orig_x) * inner_w) // crop_w
        cur_cy = pad + ((cur_src_y - orig_y) * inner_h) // crop_h

        y0 = max(0, cur_cy - 8)
        y1 = min(h - 1, cur_cy + 8)
        x0 = max(0, cur_cx - 8)
        x1 = min(w - 1, cur_cx + 8)
        for y in range(y0, y1 + 1):
            dy = y - cur_cy
            dy2 = dy * dy
            row_off = y * w
            for x in range(x0, x1 + 1):
                dx = x - cur_cx
                d2 = dx * dx + dy2
                if d2 <= 36:
                    dst[row_off + x] = COLOR_CURSOR_FILL
                elif d2 <= 64:
                    dst[row_off + x] = COLOR_CURSOR_BORDER

    return 1
