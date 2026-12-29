"""双镜 工程文件 / 轨迹 CSV 解析与逐帧参数规划（仅标准库，Python 3.9+）。

本模块不做任何像素渲染：像素全部交给 .build/blood.dylib 或 .build/rust.dylib。
这里只负责把工程文件 + 轨迹翻译成 ABI 规定的 12 个 uint32 参数。
"""

from __future__ import annotations

import bisect
import json
import math
import os
from dataclasses import dataclass, field
from typing import List, Optional, Sequence, Tuple


class StudioError(Exception):
    """面向用户的错误，消息为简体中文。CLI 捕获后打印到 stderr 并以 1 退出。"""


# ---------------------------------------------------------------------------
# 常量（来自 contract / project 约定）
# ---------------------------------------------------------------------------

MIN_DIM = 16
MAX_DIM = 8192
MAX_TIME_MS = 86_400_000
N_PARAMS = 12
N_STATE = 8

FLAG_SHOW_POINTER = 1
FLAG_CLICK = 2
FLAG_AUTO_ZOOM = 4
FLAG_MANUAL_ZOOM = 8

KNOWN_KEYS = {
    "input", "trace", "start", "end", "speed", "fps", "width", "zoom", "padding",
    "shadow", "canvasAspect", "wallpaper", "webcamEnabled",
    "radius", "top", "bottom", "smoothing", "cursor", "autoZoom", "audio",
    "manual", "captions", "webcam", "cameraMode",
}


@dataclass
class ManualZoom:
    start: float
    end: float
    x: float
    y: float


@dataclass
class Caption:
    start: float
    end: float
    text: str


@dataclass
class Project:
    path: str
    input: str
    trace: Optional[str] = None
    start: float = 0.0
    end: float = 0.0
    speed: float = 1.0
    fps: int = 30
    width: int = 0
    zoom: int = 175
    padding: int = 32
    radius: int = 20
    top: Tuple[int, int, int] = (0x46, 0x57, 0xBA)
    bottom: Tuple[int, int, int] = (0x18, 0x15, 0x31)
    smoothing: int = 65
    cursor: bool = True
    auto_zoom: bool = True
    camera_mode: str = "recordly"
    audio: bool = True
    manual: List[ManualZoom] = field(default_factory=list)
    captions: List[Caption] = field(default_factory=list)
    webcam: Optional[str] = None
    warnings: List[str] = field(default_factory=list)


# ---------------------------------------------------------------------------
# 工程文件
# ---------------------------------------------------------------------------

def _is_number(v) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(float(v))


def _num(d: dict, key: str, default: float, lo: float, hi: float, where: str = "") -> float:
    if key not in d or d[key] is None:
        return float(default)
    v = d[key]
    if not _is_number(v):
        raise StudioError(f"工程文件{where}字段 \"{key}\" 必须是数字，实际是 {json.dumps(v, ensure_ascii=False)}")
    v = float(v)
    if not (lo <= v <= hi):
        raise StudioError(f"工程文件{where}字段 \"{key}\" 超出范围 {lo:g}..{hi:g}：{v:g}")
    return v


def _int(d: dict, key: str, default: int, lo: int, hi: int) -> int:
    v = _num(d, key, default, lo, hi)
    if v != int(v):
        raise StudioError(f"工程文件字段 \"{key}\" 必须是整数：{v:g}")
    return int(v)


def _bool(d: dict, key: str, default: bool) -> bool:
    if key not in d or d[key] is None:
        return default
    v = d[key]
    if not isinstance(v, bool):
        raise StudioError(f"工程文件字段 \"{key}\" 必须是 true 或 false")
    return v


def parse_color(v, key: str) -> Tuple[int, int, int]:
    if not isinstance(v, str) or len(v) != 7 or v[0] != "#":
        raise StudioError(f"工程文件字段 \"{key}\" 必须是 #RRGGBB 颜色：{json.dumps(v, ensure_ascii=False)}")
    try:
        n = int(v[1:], 16)
    except ValueError:
        raise StudioError(f"工程文件字段 \"{key}\" 不是合法的十六进制颜色：{v}") from None
    return ((n >> 16) & 255, (n >> 8) & 255, n & 255)


def pack_color(rgb: Tuple[int, int, int]) -> int:
    """与像素相同的打包方式：R | G<<8 | B<<16 | 255<<24。"""
    r, g, b = rgb
    return (r & 255) | ((g & 255) << 8) | ((b & 255) << 16) | (255 << 24)


def _resolve_path(base_dir: str, v, key: str) -> str:
    if not isinstance(v, str) or not v.strip():
        raise StudioError(f"工程文件字段 \"{key}\" 必须是非空路径字符串")
    p = os.path.expanduser(v)
    if not os.path.isabs(p):
        p = os.path.join(base_dir, p)
    return os.path.normpath(p)


def load_project(path: str) -> Project:
    path = os.path.abspath(path)
    try:
        with open(path, "rb") as f:
            raw = f.read()
    except OSError as e:
        raise StudioError(f"无法读取工程文件 {path}：{e.strerror or e}") from None
    try:
        data = json.loads(raw.decode("utf-8-sig"))
    except UnicodeDecodeError:
        raise StudioError(f"工程文件不是 UTF-8 编码：{path}") from None
    except json.JSONDecodeError as e:
        raise StudioError(f"工程文件 JSON 格式错误（第 {e.lineno} 行第 {e.colno} 列）：{e.msg}") from None
    return project_from_dict(data, path)


def project_from_dict(data, path: str) -> Project:
    if not isinstance(data, dict):
        raise StudioError("工程文件顶层必须是 JSON 对象")
    base = os.path.dirname(os.path.abspath(path))
    if "input" not in data:
        raise StudioError("工程文件缺少必填字段 \"input\"（源视频路径）")
    p = Project(path=os.path.abspath(path), input=_resolve_path(base, data["input"], "input"))
    for k in sorted(set(data) - KNOWN_KEYS):
        p.warnings.append(f"忽略未知字段 \"{k}\"")
    if data.get("trace") is not None:
        p.trace = _resolve_path(base, data["trace"], "trace")
    webcam_enabled = _bool(data, "webcamEnabled", True)
    if data.get("webcam") is not None and webcam_enabled:
        p.webcam = _resolve_path(base, data["webcam"], "webcam")
    p.start = _num(data, "start", 0.0, 0.0, MAX_TIME_MS / 1000)
    p.end = _num(data, "end", 0.0, 0.0, MAX_TIME_MS / 1000)
    if p.end != 0 and p.end <= p.start:
        raise StudioError(f"工程文件 end（{p.end:g}）必须大于 start（{p.start:g}），或设为 0 表示到结尾")
    p.speed = _num(data, "speed", 1.0, 0.25, 4.0)
    p.fps = _int(data, "fps", 30, 1, 60)
    p.width = _int(data, "width", 0, 0, MAX_DIM)
    if p.width != 0 and (p.width % 2 != 0 or p.width < MIN_DIM):
        raise StudioError(f"工程文件 width 必须为 0（保持原尺寸）或 {MIN_DIM}..{MAX_DIM} 之间的偶数：{p.width}")
    p.zoom = _int(data, "zoom", 175, 100, 400)
    p.padding = _int(data, "padding", 32, 0, MAX_DIM)
    p.radius = _int(data, "radius", 20, 0, MAX_DIM)
    if data.get("top") is not None:
        p.top = parse_color(data["top"], "top")
    if data.get("bottom") is not None:
        p.bottom = parse_color(data["bottom"], "bottom")
    p.smoothing = _int(data, "smoothing", 65, 0, 95)
    p.cursor = _bool(data, "cursor", True)
    p.auto_zoom = _bool(data, "autoZoom", True)
    p.camera_mode = data.get("cameraMode", "recordly")
    if p.camera_mode not in ("recordly", "classic"):
        raise StudioError("工程文件的 cameraMode 只能填 recordly 或 classic")
    p.audio = _bool(data, "audio", True)

    manual = data.get("manual") or []
    if not isinstance(manual, list):
        raise StudioError("工程文件 manual 必须是数组")
    for i, m in enumerate(manual):
        where = f" manual[{i}] 的"
        if not isinstance(m, dict):
            raise StudioError(f"工程文件 manual[{i}] 必须是对象")
        for k in ("start", "end", "x", "y"):
            if k not in m:
                raise StudioError(f"工程文件 manual[{i}] 缺少字段 \"{k}\"")
        mz = ManualZoom(
            start=_num(m, "start", 0, 0, MAX_TIME_MS / 1000, where),
            end=_num(m, "end", 0, 0, MAX_TIME_MS / 1000, where),
            x=_num(m, "x", 0, 0.0, 1.0, where),
            y=_num(m, "y", 0, 0.0, 1.0, where),
        )
        if mz.end <= mz.start:
            raise StudioError(f"工程文件 manual[{i}] 的 end 必须大于 start")
        p.manual.append(mz)

    caps = data.get("captions") or []
    if not isinstance(caps, list):
        raise StudioError("工程文件 captions 必须是数组")
    for i, c in enumerate(caps):
        where = f" captions[{i}] 的"
        if not isinstance(c, dict):
            raise StudioError(f"工程文件 captions[{i}] 必须是对象")
        for k in ("start", "end", "text"):
            if k not in c:
                raise StudioError(f"工程文件 captions[{i}] 缺少字段 \"{k}\"")
        text = c["text"]
        if not isinstance(text, str):
            raise StudioError(f"工程文件 captions[{i}] 的 text 必须是字符串")
        cap = Caption(
            start=_num(c, "start", 0, 0, MAX_TIME_MS / 1000, where),
            end=_num(c, "end", 0, 0, MAX_TIME_MS / 1000, where),
            text=text.replace("\r\n", "\n").strip(),
        )
        if cap.end <= cap.start:
            raise StudioError(f"工程文件 captions[{i}] 的 end 必须大于 start")
        if cap.text:
            p.captions.append(cap)
    return p


# ---------------------------------------------------------------------------
# 轨迹 CSV
# ---------------------------------------------------------------------------

@dataclass
class Trace:
    times: List[int]
    xs: List[float]
    ys: List[float]
    click_times: List[int]
    click_xs: List[float]
    click_ys: List[float]
    clamped: int = 0

    def position(self, t_ms: float) -> Tuple[float, float]:
        """线性插值的归一化指针位置；首行之前取首行，末行之后取末行。"""
        ts = self.times
        i = bisect.bisect_right(ts, t_ms)
        if i == 0:
            return self.xs[0], self.ys[0]
        if i >= len(ts):
            return self.xs[-1], self.ys[-1]
        t0, t1 = ts[i - 1], ts[i]
        if t1 == t0:
            return self.xs[i], self.ys[i]
        a = (t_ms - t0) / (t1 - t0)
        return (self.xs[i - 1] + (self.xs[i] - self.xs[i - 1]) * a,
                self.ys[i - 1] + (self.ys[i] - self.ys[i - 1]) * a)

    def first_click_in(self, t0_ms: float, t1_ms: float) -> Optional[int]:
        """返回 [t0, t1) 内第一个点击的下标。"""
        i = bisect.bisect_left(self.click_times, t0_ms)
        if i < len(self.click_times) and self.click_times[i] < t1_ms:
            return i
        return None


def load_trace(path: str) -> Trace:
    try:
        f = open(path, "r", encoding="utf-8-sig", newline="")
    except OSError as e:
        raise StudioError(f"无法读取轨迹文件 {path}：{e.strerror or e}") from None
    times: List[int] = []
    xs: List[float] = []
    ys: List[float] = []
    cts: List[int] = []
    cxs: List[float] = []
    cys: List[float] = []
    clamped = 0
    with f:
        header = f.readline().strip().replace(" ", "")
        if header != "time_ms,x,y,click":
            raise StudioError(f"轨迹文件表头必须是 time_ms,x,y,click，实际是：{header[:60]}")
        prev = -1
        for lineno, line in enumerate(f, start=2):
            line = line.strip()
            if not line:
                continue
            parts = line.split(",")
            if len(parts) != 4:
                raise StudioError(f"轨迹文件第 {lineno} 行应有 4 列：{line[:60]}")
            try:
                t = int(parts[0])
                x = float(parts[1])
                y = float(parts[2])
                c = int(parts[3])
            except ValueError:
                raise StudioError(f"轨迹文件第 {lineno} 行无法解析：{line[:60]}") from None
            if t < 0 or t > MAX_TIME_MS:
                raise StudioError(f"轨迹文件第 {lineno} 行 time_ms 超出范围：{t}")
            if t < prev:
                raise StudioError(f"轨迹文件第 {lineno} 行 time_ms 倒退（{t} < {prev}），必须单调不减")
            if not (math.isfinite(x) and math.isfinite(y)):
                raise StudioError(f"轨迹文件第 {lineno} 行坐标不是有限数字")
            if c not in (0, 1):
                raise StudioError(f"轨迹文件第 {lineno} 行 click 只能是 0 或 1：{c}")
            if not (0.0 <= x <= 1.0 and 0.0 <= y <= 1.0):
                clamped += 1
                x = min(1.0, max(0.0, x))
                y = min(1.0, max(0.0, y))
            prev = t
            times.append(t)
            xs.append(x)
            ys.append(y)
            if c:
                cts.append(t)
                cxs.append(x)
                cys.append(y)
    if not times:
        raise StudioError(f"轨迹文件没有数据行：{path}")
    return Trace(times, xs, ys, cts, cxs, cys, clamped)


# ---------------------------------------------------------------------------
# 输出尺寸 / 时间轴
# ---------------------------------------------------------------------------

def output_size(src_w: int, src_h: int, width: int) -> Tuple[int, int]:
    """width=0 保持原尺寸（奇数向下取偶，便于 yuv420p 编码），否则按宽度等比缩放，高取偶。"""
    if src_w <= 0 or src_h <= 0:
        raise StudioError("无法确定源视频尺寸")
    if width == 0:
        w = src_w - (src_w % 2)
        h = src_h - (src_h % 2)
    else:
        w = width
        h = int(round(width * src_h / src_w / 2.0)) * 2
    if not (MIN_DIM <= w <= MAX_DIM and MIN_DIM <= h <= MAX_DIM):
        raise StudioError(f"输出尺寸 {w}x{h} 超出引擎支持范围（每边 {MIN_DIM}..{MAX_DIM}），请调整 width")
    return w, h


def engine_max_inset(w: int, h: int) -> int:
    return min(w, h) // 4


@dataclass
class Clip:
    start: float          # 源视频秒
    end: float            # 源视频秒（已解析 0=结尾）
    speed: float
    fps: int

    @property
    def out_duration(self) -> float:
        return (self.end - self.start) / self.speed

    @property
    def frame_count(self) -> int:
        n = int(math.ceil(self.out_duration * self.fps - 1e-6))
        return max(1, n)

    def frame_ms(self, i: int) -> int:
        """输出时间轴上第 i 帧的毫秒（整数四舍五入，单调不减）。"""
        return (i * 2000 + self.fps) // (2 * self.fps)

    def source_time(self, i: int) -> float:
        return self.start + i * self.speed / self.fps

    def to_output(self, src_seconds: float) -> float:
        return (src_seconds - self.start) / self.speed


def resolve_clip(project: Project, duration: float) -> Clip:
    if duration <= 0:
        raise StudioError("无法确定源视频时长")
    end = project.end if project.end > 0 else duration
    if end > duration + 1e-3:
        end = duration
        project.warnings.append(f"end 超过视频时长，已截到 {duration:.3f} 秒")
    end = min(end, duration)
    if project.start >= end:
        raise StudioError(f"start（{project.start:g} 秒）不在视频时长（{duration:.3f} 秒）之内")
    clip = Clip(project.start, end, project.speed, project.fps)
    if clip.out_duration * 1000 > MAX_TIME_MS:
        raise StudioError("输出时长超过 24 小时上限")
    return clip


# ---------------------------------------------------------------------------
# 逐帧参数
# ---------------------------------------------------------------------------

class ParamPlanner:
    """把工程 + 轨迹翻译成 ABI 参数。坐标统一用输出（=引擎）像素。

    约定：
      * time_ms 为输出时间轴毫秒（剪辑起点为 0，已除以 speed），所以点击动画以成片速度播放。
      * 第 i 帧代表源时间窗 [s_i, s_i + speed/fps)，窗内有点击即置 click 位，
        并把这一帧的原始指针设为点击位置（引擎据此记录焦点）。
      * 手动缩放区间内：置 manual 位，原始指针=手动焦点，隐藏光标，不发点击。
      * 没有轨迹：指针放在画面中心且不显示，没有点击，手动缩放照常。
    """

    def __init__(self, project: Project, trace: Optional[Trace], w: int, h: int):
        self.p = project
        self.trace = trace
        self.w = w
        self.h = h
        lim = engine_max_inset(w, h)
        self.padding = min(project.padding, lim)
        self.radius = min(project.radius, lim)
        self.top = pack_color(project.top)
        self.bottom = pack_color(project.bottom)

    def _px(self, xn: float, yn: float) -> Tuple[int, int]:
        x = int(math.floor(xn * self.w))
        y = int(math.floor(yn * self.h))
        return min(self.w - 1, max(0, x)), min(self.h - 1, max(0, y))

    def manual_at(self, src_s: float) -> Optional[ManualZoom]:
        hit = None
        for m in self.p.manual:
            if m.start <= src_s < m.end:
                if hit is None or m.start >= hit.start:
                    hit = m
        return hit

    def fill(self, out, time_ms: int, src_s: float, window_s: float) -> None:
        """写入 12 个参数到 out（任意支持下标赋值的序列，如 ctypes 数组）。"""
        p = self.p
        flags = 0
        m = self.manual_at(src_s)
        if m is not None:
            x, y = self._px(m.x, m.y)
            flags |= FLAG_MANUAL_ZOOM
        elif self.trace is not None:
            t0 = src_s * 1000.0
            ci = self.trace.first_click_in(t0, (src_s + window_s) * 1000.0)
            if ci is not None:
                x, y = self._px(self.trace.click_xs[ci], self.trace.click_ys[ci])
                flags |= FLAG_CLICK
            else:
                x, y = self._px(*self.trace.position(t0))
            if p.cursor:
                flags |= FLAG_SHOW_POINTER
        else:
            x, y = self.w // 2, self.h // 2
        if p.auto_zoom:
            flags |= FLAG_AUTO_ZOOM
        out[0] = self.w
        out[1] = self.h
        out[2] = time_ms
        out[3] = x
        out[4] = y
        out[5] = flags
        out[6] = p.zoom
        out[7] = self.padding
        out[8] = self.radius
        out[9] = self.top
        out[10] = self.bottom
        out[11] = p.smoothing

    def fill_frame(self, out, clip: Clip, i: int) -> None:
        self.fill(out, clip.frame_ms(i), clip.source_time(i), clip.speed / clip.fps)


# ---------------------------------------------------------------------------
# 字幕时间段（源秒 -> 输出秒，合并重叠）
# ---------------------------------------------------------------------------

@dataclass
class CaptionSegment:
    t0: float   # 输出秒
    t1: float
    text: str


def caption_segments(captions: Sequence[Caption], clip: Clip) -> List[CaptionSegment]:
    """把字幕裁到剪辑范围并换算到输出时间轴；重叠部分合并成多行（按开始时间排序）。"""
    items = []
    for idx, c in enumerate(captions):
        s = max(c.start, clip.start)
        e = min(c.end, clip.end)
        if e <= s:
            continue
        items.append((clip.to_output(s), clip.to_output(e), idx, c.text))
    if not items:
        return []
    cuts = sorted({t for it in items for t in (it[0], it[1])})
    segs: List[CaptionSegment] = []
    for a, b in zip(cuts, cuts[1:]):
        active = sorted((it for it in items if it[0] <= a and it[1] >= b), key=lambda it: (it[0], it[2]))
        if not active:
            continue
        text = "\n".join(it[3] for it in active)
        if segs and segs[-1].text == text and abs(segs[-1].t1 - a) < 1e-9:
            segs[-1].t1 = b
        else:
            segs.append(CaptionSegment(a, b, text))
    return segs


def captions_at(captions: Sequence[Caption], src_s: float) -> str:
    active = sorted(((c.start, i, c.text) for i, c in enumerate(captions) if c.start <= src_s < c.end))
    return "\n".join(t for _, _, t in active)
