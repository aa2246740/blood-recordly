"""双镜 C ABI 绑定、缓冲区工具与确定性合成帧/轨迹生成器（仅 Python 3.9+ 标准库）。"""

from __future__ import annotations

import ctypes
import hashlib
import math
import struct
from pathlib import Path
from typing import List, Sequence, Tuple

PARAMS_LEN = 12
STATE_LEN = 8

FLAG_SHOW_POINTER = 1
FLAG_CLICK = 2
FLAG_AUTO_ZOOM = 4
FLAG_MANUAL_ZOOM = 8

U32Ptr = ctypes.POINTER(ctypes.c_uint32)


def pack_rgba(r: int, g: int, b: int, a: int = 255) -> int:
    """按小端 RGBA 契约打包像素：R | (G << 8) | (B << 16) | (A << 24)。"""
    return (r & 0xFF) | ((g & 0xFF) << 8) | ((b & 0xFF) << 16) | ((a & 0xFF) << 24)


def parse_hex_rgb(hex_color: str, a: int = 255) -> int:
    """将 #RRGGBB 解析为与像素同格式的小端 uint32。"""
    s = hex_color.strip()
    if s.startswith("#"):
        s = s[1:]
    if len(s) != 6:
        raise ValueError(f"Invalid hex RGB color: {hex_color!r}")
    r = int(s[0:2], 16)
    g = int(s[2:4], 16)
    b = int(s[4:6], 16)
    return pack_rgba(r, g, b, a)


DEFAULT_BG_TOP = parse_hex_rgb("#4657BA")
DEFAULT_BG_BOTTOM = parse_hex_rgb("#181531")
COLOR_CLICK_RING = parse_hex_rgb("#FFAC44")
COLOR_CURSOR_FILL = parse_hex_rgb("#FFFFFF")
COLOR_CURSOR_BORDER = parse_hex_rgb("#182335")


class EngineLoadError(RuntimeError):
    """动态库缺失、无法加载或缺少 render_frame 导出符号。"""


class EngineLib:
    """独立加载单个引擎 dylib 并暴露严格类型签名的 render_frame。"""

    def __init__(self, name: str, dylib_path: Path) -> None:
        self.name = name
        self.path = dylib_path
        if not dylib_path.is_file():
            raise EngineLoadError(f"{name} 动态库不存在: {dylib_path}")
        try:
            self._cdll = ctypes.CDLL(str(dylib_path))
        except OSError as exc:
            raise EngineLoadError(f"{name} 动态库加载失败 ({dylib_path}): {exc}") from exc
        try:
            fn = self._cdll.render_frame
        except AttributeError as exc:
            raise EngineLoadError(f"{name} 动态库缺少导出符号 render_frame: {dylib_path}") from exc
        fn.argtypes = [
            U32Ptr,
            ctypes.c_size_t,
            U32Ptr,
            ctypes.c_size_t,
            U32Ptr,
            ctypes.c_size_t,
            U32Ptr,
            ctypes.c_size_t,
        ]
        fn.restype = ctypes.c_int32
        self.render_frame = fn

    def call(
        self,
        src: ctypes.Array,
        dst: ctypes.Array,
        params: ctypes.Array,
        state: ctypes.Array,
        src_n: int = -1,
        dst_n: int = -1,
        params_n: int = -1,
        state_n: int = -1,
    ) -> int:
        return int(
            self.render_frame(
                src,
                len(src) if src_n < 0 else src_n,
                dst,
                len(dst) if dst_n < 0 else dst_n,
                params,
                len(params) if params_n < 0 else params_n,
                state,
                len(state) if state_n < 0 else state_n,
            )
        )


def make_u32_buffer(length: int) -> ctypes.Array:
    return (ctypes.c_uint32 * length)()


def make_params(
    w: int,
    h: int,
    time_ms: int,
    pointer_x: int,
    pointer_y: int,
    flags: int,
    zoom_percent: int,
    padding_px: int,
    radius_px: int,
    bg_top: int = DEFAULT_BG_TOP,
    bg_bottom: int = DEFAULT_BG_BOTTOM,
    smoothing_percent: int = 65,
) -> ctypes.Array:
    return (ctypes.c_uint32 * PARAMS_LEN)(
        w & 0xFFFFFFFF,
        h & 0xFFFFFFFF,
        time_ms & 0xFFFFFFFF,
        pointer_x & 0xFFFFFFFF,
        pointer_y & 0xFFFFFFFF,
        flags & 0xFFFFFFFF,
        zoom_percent & 0xFFFFFFFF,
        padding_px & 0xFFFFFFFF,
        radius_px & 0xFFFFFFFF,
        bg_top & 0xFFFFFFFF,
        bg_bottom & 0xFFFFFFFF,
        smoothing_percent & 0xFFFFFFFF,
    )


def make_state(values: Sequence[int] = (0, 0, 0, 0, 0, 0, 0, 0)) -> ctypes.Array:
    arr = (ctypes.c_uint32 * len(values))(*(v & 0xFFFFFFFF for v in values))
    return arr


def buffer_sha256(buf: ctypes.Array) -> str:
    return hashlib.sha256(memoryview(buf).cast("B")).hexdigest()


def buffers_equal(a: ctypes.Array, b: ctypes.Array) -> bool:
    return memoryview(a).cast("B") == memoryview(b).cast("B")


def find_first_pixel_diff(
    a: ctypes.Array, b: ctypes.Array, w: int
) -> Tuple[int, int, int, int, int]:
    """返回首个不一致像素的 (index, x, y, val_a, val_b)。"""
    n = min(len(a), len(b))
    for i in range(n):
        va = int(a[i])
        vb = int(b[i])
        if va != vb:
            return (i, i % w, i // w, va, vb)
    return (-1, -1, -1, 0, 0)


def fill_sentinel_buffer(length: int, seed: int = 0x13579BDF) -> ctypes.Array:
    """构造非零哨兵像素缓冲，用于验证非法调用绝不改写 dst。"""
    buf = make_u32_buffer(length)
    raw = bytearray(length * 4)
    # 构造 64 字节不重复块再平铺，速度极快
    pat = bytearray(64)
    for k in range(16):
        v = (seed ^ ((k + 1) * 0x9E3779B1)) & 0xFFFFFFFF
        struct.pack_into("<I", pat, k * 4, v)
    full_chunks, rem = divmod(length * 4, 64)
    raw[: full_chunks * 64] = bytes(pat) * full_chunks
    if rem:
        raw[full_chunks * 64 :] = pat[:rem]
    ctypes.memmove(buf, (ctypes.c_char * len(raw)).from_buffer(raw), len(raw))
    return buf


def generate_synthetic_frame(
    w: int,
    h: int,
    frame_idx: int,
    alpha_mode: str = "opaque",
) -> ctypes.Array:
    """快速生成确定性、逐帧变化的 RGBA 合成画面（支持 4K 毫秒级生成）。

    画面包含：横向渐变基底 + 随帧平移的网格/UI 色块 + 高频棋盘条纹，
    确保任何最近邻采样、裁切原点、圆角或透明度处理偏差都会表现为像素差异。
    """
    row_bytes = w * 4
    total_bytes = row_bytes * h
    raw = bytearray(total_bytes)

    # 预先构造 4 种基础行模板（O(w)），再按行模式快速整行切片填充（O(h)）
    phase = (frame_idx * 17) & 0xFF
    alpha_cycle = (255, 255, 255, 255) if alpha_mode == "opaque" else (0, 64, 173, 254)

    base_rows: List[bytes] = []
    for variant in range(4):
        rb = bytearray(row_bytes)
        v_shift = (variant * 41 + phase) & 0xFF
        for x in range(w):
            r = (x * 3 + v_shift) & 0xFF
            g = ((x * 5) ^ (v_shift + 73)) & 0xFF
            b = (255 - ((x * 7 + variant * 29 + frame_idx * 11) & 0xFF)) & 0xFF
            a = alpha_cycle[(x + variant + frame_idx) & 3]
            off = x * 4
            rb[off] = r
            rb[off + 1] = g
            rb[off + 2] = b
            rb[off + 3] = a
        base_rows.append(bytes(rb))

    # 用行切片偏移拼出全图（每行水平滚动，形成丰富二维高频纹理）
    for y in range(h):
        tmpl = base_rows[(y + frame_idx) & 3]
        shift_px = ((y * 3 + frame_idx * 13) % w)
        shift_b = shift_px * 4
        row_off = y * row_bytes
        if shift_b == 0:
            raw[row_off : row_off + row_bytes] = tmpl
        else:
            split = row_bytes - shift_b
            raw[row_off : row_off + split] = tmpl[shift_b:]
            raw[row_off + split : row_off + row_bytes] = tmpl[:shift_b]

    # 叠加两个随帧移动的高对比“窗口/按钮”矩形，增强语义结构
    rect_specs = [
        (
            (frame_idx * 23) % max(1, w - max(4, w // 5)),
            (frame_idx * 15) % max(1, h - max(4, h // 5)),
            max(4, w // 5),
            max(4, h // 5),
            (235, 92, 68, alpha_cycle[0]),
        ),
        (
            (w // 3 + frame_idx * 19) % max(1, w - max(4, w // 6)),
            (h // 2 + frame_idx * 11) % max(1, h - max(4, h // 6)),
            max(4, w // 6),
            max(4, h // 6),
            (46, 204, 152, alpha_cycle[2]),
        ),
    ]
    for rx, ry, rw, rh, rgba in rect_specs:
        x0 = max(0, min(rx, w - 1))
        y0 = max(0, min(ry, h - 1))
        x1 = min(w, x0 + rw)
        y1 = min(h, y0 + rh)
        span_px = x1 - x0
        if span_px <= 0 or y1 <= y0:
            continue
        fill_line = bytes(rgba) * span_px
        x0_b = x0 * 4
        x1_b = x1 * 4
        for y in range(y0, y1):
            off = y * row_bytes
            raw[off + x0_b : off + x1_b] = fill_line

    buf = make_u32_buffer(w * h)
    ctypes.memmove(buf, (ctypes.c_char * total_bytes).from_buffer(raw), total_bytes)
    return buf


def build_representative_trace(
    w: int,
    h: int,
    n_frames: int,
    fps: int = 30,
    zoom_percent: int = 175,
    padding_px: int = 32,
    radius_px: int = 20,
    smoothing_percent: int = 65,
    bg_top: int = DEFAULT_BG_TOP,
    bg_bottom: int = DEFAULT_BG_BOTTOM,
) -> List[ctypes.Array]:
    """构建贴近真实录屏导出的确定性轨迹：移动光标 + 两次点击自动缩放 + 手动缩放段。"""
    max_pr = min(w, h) // 4
    pad = min(padding_px, max_pr)
    rad = min(radius_px, max_pr)

    # 按总帧数比例放置两次点击和一段手动缩放，确保短/长模式都覆盖全路径
    click_frames = {
        max(1, n_frames // 9),
        max(2, (n_frames * 58) // 100),
    }
    manual_start = (n_frames * 78) // 100
    manual_end = (n_frames * 92) // 100

    params_seq: List[ctypes.Array] = []
    for i in range(n_frames):
        time_ms = int(round(i * 1000.0 / fps))
        u = i / max(1, n_frames - 1)
        # 平滑利萨如轨迹，覆盖四角与中心区域
        px = int(round((0.12 + 0.76 * (0.5 + 0.5 * math.sin(2.0 * math.pi * u * 1.35 + 0.3))) * (w - 1)))
        py = int(round((0.12 + 0.76 * (0.5 + 0.5 * math.cos(2.0 * math.pi * u * 1.85 + 0.7))) * (h - 1)))
        px = max(0, min(w - 1, px))
        py = max(0, min(h - 1, py))

        flags = FLAG_SHOW_POINTER | FLAG_AUTO_ZOOM
        if i in click_frames:
            flags |= FLAG_CLICK
        if manual_start <= i < manual_end:
            flags |= FLAG_MANUAL_ZOOM

        params_seq.append(
            make_params(
                w=w,
                h=h,
                time_ms=time_ms,
                pointer_x=px,
                pointer_y=py,
                flags=flags,
                zoom_percent=zoom_percent,
                padding_px=pad,
                radius_px=rad,
                bg_top=bg_top,
                bg_bottom=bg_bottom,
                smoothing_percent=smoothing_percent,
            )
        )
    return params_seq
