#!/usr/bin/env python3
"""双镜 · 点击运镜时间线规划。

读取工程（.duojing / .json）与点击轨迹 CSV，把点击按裁剪和变速投影到成片时间，
连同已有手动聚焦（作为保留区间）交给原生库导出的 suggest_zooms 计算建议，
再把结果换算回原始视频秒数，追加为可编辑的手动聚焦并关闭自动缩放，写入新工程。

    python3 timeline/plan.py original.duojing edited.duojing --engine blood

只用 Python 3.9+ 标准库；分组与时长算法全部在原生库里，这里只做投影、校验和读写。
"""

import argparse
import csv
import ctypes
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
from fractions import Fraction

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENGINES = ("blood", "rust")
MAX_DURATION_MS = 86_400_000
NORM = 1_000_000
PATH_KEYS = ("input", "trace", "webcam")
TRACE_HEADER = ["time_ms", "x", "y", "click"]


class PlanError(Exception):
    """面向用户的错误，消息为中文。"""


# ---------------------------------------------------------------- 数值工具


def _number(value, what):
    """把 JSON 数值转成精确分数；拒绝布尔、字符串、NaN、无穷。"""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise PlanError(f"{what} 必须是数字，实际为 {json.dumps(value, ensure_ascii=False)}")
    if isinstance(value, float) and not math.isfinite(value):
        raise PlanError(f"{what} 必须是有限数字")
    # 用十进制表示构造，0.3 就是 3/10，避免二进制浮点误差影响取整。
    return Fraction(repr(value)) if isinstance(value, float) else Fraction(value)


def _ceil(x):
    return -((-x.numerator) // x.denominator)


def _floor(x):
    return x.numerator // x.denominator


# ---------------------------------------------------------------- 工程与轨迹


class Clip:
    """一段输入：原始时间 [start_ms, end_ms)（精确分数毫秒）按 speed 播放。"""

    def __init__(self, start_ms, end_ms, speed):
        if end_ms <= start_ms:
            raise PlanError("裁剪终点必须晚于起点")
        self.start_ms = start_ms
        self.end_ms = end_ms
        self.speed = speed
        self.duration = _ceil((end_ms - start_ms) / speed)
        if self.duration < 1:
            raise PlanError("裁剪后的成片时长不足 1 毫秒")
        if self.duration > MAX_DURATION_MS:
            raise PlanError("裁剪变速后的成片超过 24 小时，超出引擎上限")

    def to_edited(self, source_ms):
        """原始毫秒 -> 成片毫秒（向下取整）；不在保留片段内返回 None。"""
        if source_ms < self.start_ms or source_ms >= self.end_ms:
            return None
        return _floor((source_ms - self.start_ms) / self.speed)

    def interval_to_edited(self, a_ms, b_ms):
        """原始区间 -> 成片区间，向外取整保证完整覆盖；与片段无交集返回 None。"""
        a = max(0, _floor((a_ms - self.start_ms) / self.speed))
        b = min(self.duration, _ceil((b_ms - self.start_ms) / self.speed))
        return (a, b) if a < b else None

    def interval_to_source(self, a, b):
        """成片区间 -> 原始整数毫秒，向内取整，保证不碰到相邻保留区间。

        窗口不足 1 毫秒时返回 None，由调用方决定是否扩成 1 毫秒。
        """
        s = _ceil(self.start_ms + a * self.speed)
        e = min(_floor(self.start_ms + b * self.speed), _floor(self.end_ms))
        return (s, e) if s < e else None


def load_project(path):
    try:
        with open(path, "r", encoding="utf-8-sig") as f:
            data = json.load(f)
    except OSError as e:
        raise PlanError(f"无法读取工程文件：{e.strerror or e}")
    except (ValueError, UnicodeDecodeError) as e:
        raise PlanError(f"工程文件不是合法的 UTF-8 JSON：{e}")
    if not isinstance(data, dict):
        raise PlanError("工程文件顶层必须是对象")
    if not isinstance(data.get("input"), str) or not data["input"]:
        raise PlanError("工程文件缺少必填字段 input（视频路径）")
    for key in PATH_KEYS[1:]:
        if key in data and not isinstance(data[key], str):
            raise PlanError(f"{key} 必须是路径字符串")
    return data


def resolve(path, base_dir):
    return os.path.normpath(path if os.path.isabs(path) else os.path.join(base_dir, path))


def probe_duration_ms(video):
    """end=0 时用 ffprobe 读取视频时长（精确分数毫秒）。"""
    if shutil.which("ffprobe") is None:
        raise PlanError("工程 end=0 需要 ffprobe 读取视频时长，但 PATH 中找不到 ffprobe")
    if not os.path.isfile(video):
        raise PlanError(f"工程 end=0 需要读取视频时长，但找不到视频：{video}")
    cmd = ["ffprobe", "-v", "error", "-show_entries", "format=duration",
           "-of", "default=noprint_wrappers=1:nokey=1", video]
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise PlanError(f"ffprobe 运行失败：{e}")
    text = out.stdout.strip().splitlines()[0].strip() if out.stdout.strip() else ""
    try:
        seconds = Fraction(text)
    except (ValueError, ZeroDivisionError):
        raise PlanError(f"ffprobe 无法读取视频时长：{out.stderr.strip() or text or '无输出'}")
    if seconds <= 0:
        raise PlanError("ffprobe 报告的视频时长不是正数")
    return seconds * 1000


def build_clip(project, project_dir):
    start = _number(project.get("start", 0), "start")
    end = _number(project.get("end", 0), "end")
    speed = _number(project.get("speed", 1), "speed")
    if start < 0:
        raise PlanError("start 不能为负数")
    if end < 0:
        raise PlanError("end 不能为负数（0 表示到视频结尾）")
    if not Fraction(1, 4) <= speed <= 4:
        raise PlanError("speed 必须在 0.25 到 4 之间")
    start_ms = start * 1000
    end_ms = end * 1000 if end > 0 else probe_duration_ms(resolve(project["input"], project_dir))
    if end_ms <= start_ms:
        raise PlanError("裁剪终点 end 必须晚于起点 start")
    return Clip(start_ms, end_ms, speed)


def parse_manual(project):
    """校验已有手动聚焦，返回 [(start_ms, end_ms)]（精确分数）。"""
    manual = project.get("manual", [])
    if not isinstance(manual, list):
        raise PlanError("manual 必须是数组")
    spans = []
    for i, m in enumerate(manual, 1):
        if not isinstance(m, dict):
            raise PlanError(f"manual 第 {i} 项必须是对象")
        for key in ("start", "end", "x", "y"):
            if key not in m:
                raise PlanError(f"manual 第 {i} 项缺少 {key}")
        s = _number(m["start"], f"manual 第 {i} 项 start")
        e = _number(m["end"], f"manual 第 {i} 项 end")
        x = _number(m["x"], f"manual 第 {i} 项 x")
        y = _number(m["y"], f"manual 第 {i} 项 y")
        if s < 0 or e <= s:
            raise PlanError(f"manual 第 {i} 项时间无效：需要 0 <= start < end")
        if not (0 <= x <= 1 and 0 <= y <= 1):
            raise PlanError(f"manual 第 {i} 项焦点 x、y 必须在 0 到 1 之间")
        spans.append((s * 1000, e * 1000))
    return spans


def reservations(clip, manual_spans):
    """手动聚焦 -> 成片内排好序、互不重叠（重叠或相接即合并）的保留区间。"""
    edited = sorted(r for r in (clip.interval_to_edited(a, b) for a, b in manual_spans) if r)
    merged = []
    for a, b in edited:
        if merged and a <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], b)
        else:
            merged.append([a, b])
    return [(a, b) for a, b in merged]


def read_clicks(path):
    """读取轨迹 CSV，返回点击 [(time_ms, x_frac, y_frac)]，严格校验格式。"""
    try:
        f = open(path, "r", encoding="utf-8-sig", newline="")
    except OSError as e:
        raise PlanError(f"无法读取点击轨迹：{e.strerror or e}（{path}）")
    clicks = []
    with f:
        rows = csv.reader(f)
        header = next(rows, None)
        if header is None or [h.strip() for h in header] != TRACE_HEADER:
            raise PlanError("点击轨迹表头必须是 time_ms,x,y,click")
        prev = -1
        for row in rows:
            line = rows.line_num
            if not row or all(not c.strip() for c in row):
                continue
            if len(row) != 4:
                raise PlanError(f"点击轨迹第 {line} 行应有 4 列")
            t_text, x_text, y_text, c_text = (c.strip() for c in row)
            if not t_text.isdigit():
                raise PlanError(f"点击轨迹第 {line} 行 time_ms 必须是非负整数")
            t = int(t_text)
            if t < prev:
                raise PlanError(f"点击轨迹第 {line} 行时间倒退")
            prev = t
            try:
                x, y = Fraction(x_text), Fraction(y_text)
            except (ValueError, ZeroDivisionError):
                raise PlanError(f"点击轨迹第 {line} 行坐标不是数字")
            if not (0 <= x <= 1 and 0 <= y <= 1):
                raise PlanError(f"点击轨迹第 {line} 行坐标必须在 0 到 1 之间")
            if c_text not in ("0", "1"):
                raise PlanError(f"点击轨迹第 {line} 行 click 只能是 0 或 1")
            if c_text == "1":
                clicks.append((t, x, y))
    return clicks


def project_clicks(clip, clicks):
    """点击 -> 成片毫秒三元组，裁掉片段外的点击；坐标转为 0..1000000 整数。"""
    out = []
    for t, x, y in clicks:
        te = clip.to_edited(Fraction(t))
        if te is not None:
            # 半值向上（离 0 方向），不用 Python round 的银行家舍入，避免 0.0000005 被舍成 0。
            out.append((te, int(x * NORM + Fraction(1, 2)), int(y * NORM + Fraction(1, 2))))
    return out


# ---------------------------------------------------------------- 原生库


class Engine:
    def __init__(self, lib_path, name):
        self.name = name
        if not os.path.isfile(lib_path):
            raise PlanError(f"找不到 {name} 引擎动态库：{lib_path}（请先构建）")
        try:
            self.lib = ctypes.CDLL(lib_path)
        except OSError as e:
            raise PlanError(f"无法加载 {name} 引擎动态库：{e}")
        try:
            fn = self.lib.suggest_zooms
        except AttributeError:
            raise PlanError(f"{name} 引擎动态库还没有导出 suggest_zooms")
        P = ctypes.POINTER(ctypes.c_uint32)
        fn.argtypes = [P, ctypes.c_size_t, P, ctypes.c_size_t, P, ctypes.c_size_t, ctypes.c_uint32]
        fn.restype = ctypes.c_int32
        self.fn = fn
        self.trap = getattr(self.lib, "blood_last_trap_code", None)
        if self.trap is not None:
            self.trap.argtypes = []
            self.trap.restype = ctypes.c_int32

    def raw(self, clicks, reserved, out_n, duration):
        """直接调用原生函数，返回 (返回值, 输出缓冲)。缓冲至少 1 个元素，指针永不为空。"""
        def buf(values, n):
            arr = (ctypes.c_uint32 * max(1, n))()
            for i, v in enumerate(values):
                arr[i] = v
            return arr
        c = buf(clicks, len(clicks))
        r = buf(reserved, len(reserved))
        o = buf((), out_n)
        rc = self.fn(c, len(clicks), r, len(reserved), o, out_n, duration)
        if self.trap is not None and self.trap() != 0:
            raise PlanError(f"{self.name} 引擎内部出错（trap {self.trap()}）")
        return rc, list(o)[:out_n]

    def suggest(self, clicks, reserved, duration):
        """clicks: [(t,x,y)]，reserved: [(a,b)]，均为成片毫秒。返回 [(s,e,x,y)]。"""
        flat_c = [v for c in clicks for v in c]
        flat_r = [v for r in reserved for v in r]
        if len(flat_c) > 0xFFFFFFFF // 2:
            raise PlanError("点击数量过多")
        rc, out = self.raw(flat_c, flat_r, 4 * len(clicks), duration)
        if rc < 0:
            raise PlanError(f"{self.name} 引擎拒绝了输入（返回 {rc}）")
        if rc > len(clicks):
            raise PlanError(f"{self.name} 引擎返回的建议数量异常：{rc}")
        regions = [tuple(out[4 * i:4 * i + 4]) for i in range(rc)]
        prev_end = 0
        for s, e, x, y in regions:
            ok = prev_end <= s < e <= duration and x <= NORM and y <= NORM
            ok = ok and all(e <= a or s >= b for a, b in reserved)
            if not ok:
                raise PlanError(f"{self.name} 引擎返回了非法区间 {[s, e, x, y]}")
            prev_end = e
        return regions


def engine_path(name):
    return os.path.join(REPO_ROOT, ".build", f"{name}.dylib")


# ---------------------------------------------------------------- 输出


def _same_path(a, b):
    try:
        if os.path.exists(a) and os.path.exists(b):
            return os.path.samefile(a, b)
    except OSError:
        pass
    return os.path.normcase(os.path.realpath(a)) == os.path.normcase(os.path.realpath(b))


def rebase_paths(project, src_dir, dst_dir):
    """相对素材路径按新工程位置重写；绝对路径保持不变。"""
    for key in PATH_KEYS:
        value = project.get(key)
        if isinstance(value, str) and value and not os.path.isabs(value):
            absolute = resolve(value, src_dir)
            try:
                project[key] = os.path.relpath(absolute, dst_dir)
            except ValueError:
                project[key] = absolute


def _seconds(ms):
    return round(ms / 1000, 3)


def _one_ms(clip, manual_spans):
    """向内取整被压没时，贴着成片起点找与手动聚焦不重叠的 1 毫秒。"""
    lo = _ceil(clip.start_ms)
    hi = _floor(clip.end_ms)
    if hi - lo < 1:
        return None
    blocked = sorted((max(lo, _ceil(a)), min(hi, _floor(b))) for a, b in manual_spans if _ceil(a) < hi and _floor(b) > lo)
    cursor = lo
    for a, b in blocked:
        if a - cursor >= 1:
            return (cursor, cursor + 1)
        cursor = max(cursor, b)
    if hi - cursor >= 1:
        return (cursor, cursor + 1)
    return None


def plan(src, dst, engine, trace=None, force=False):
    """执行规划，返回 (新增条数, 保留条数, 因取整丢弃条数)。"""
    src = os.path.abspath(src)
    dst = os.path.abspath(dst)
    if _same_path(src, dst):
        raise PlanError("输出路径与输入工程相同，规划工具绝不覆盖原工程，请换一个文件名")
    project = load_project(src)
    src_dir = os.path.dirname(src)
    dst_dir = os.path.dirname(dst)
    for key in PATH_KEYS:
        if isinstance(project.get(key), str) and project[key] and _same_path(resolve(project[key], src_dir), dst):
            raise PlanError(f"输出路径与工程素材 {key} 相同，拒绝覆盖")
    trace_path = os.path.abspath(trace) if trace else None
    if trace_path is None:
        if not project.get("trace"):
            raise PlanError("工程没有 trace 点击轨迹，请用 --trace 指定 CSV")
        trace_path = resolve(project["trace"], src_dir)
    if _same_path(trace_path, dst):
        raise PlanError("输出路径与点击轨迹相同，拒绝覆盖")
    if os.path.exists(dst) and not force:
        raise PlanError(f"输出文件已存在：{dst}（确认覆盖请加 --force）")
    if not os.path.isdir(dst_dir):
        raise PlanError(f"输出目录不存在：{dst_dir}")

    clip = build_clip(project, src_dir)
    manual_spans = parse_manual(project)
    reserved = reservations(clip, manual_spans)
    clicks = project_clicks(clip, read_clicks(trace_path))
    regions = engine.suggest(clicks, reserved, clip.duration)

    added, dropped = [], 0
    for s, e, x, y in regions:
        span = clip.interval_to_source(s, e) or _one_ms(clip, manual_spans)
        if span is None:
            dropped += 1
            continue
        added.append({"start": _seconds(span[0]), "end": _seconds(span[1]),
                      "x": round(x / NORM, 6), "y": round(y / NORM, 6)})
    existing = list(project.get("manual", []))
    combined = existing + added
    combined.sort(key=lambda m: m["start"])  # 稳定排序，已有条目内容原样保留
    project["manual"] = combined
    project["autoZoom"] = False
    rebase_paths(project, src_dir, dst_dir)

    text = json.dumps(project, ensure_ascii=False, indent=2) + "\n"
    fd, tmp = tempfile.mkstemp(prefix=".timeline-", suffix=".tmp", dir=dst_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.replace(tmp, dst)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return len(added), len(existing), dropped


def main(argv=None):
    ap = argparse.ArgumentParser(description="双镜：根据点击轨迹生成可编辑的运镜时间线（不修改原工程）")
    ap.add_argument("project", help="原工程 .duojing / .json")
    ap.add_argument("output", help="新工程路径（不能与原工程相同）")
    ap.add_argument("--engine", choices=ENGINES, default="blood", help="使用的原生引擎")
    ap.add_argument("--trace", help="另行指定点击轨迹 CSV（默认用工程里的 trace）")
    ap.add_argument("--force", action="store_true", help="允许覆盖已存在的输出文件（原工程始终不覆盖）")
    ap.add_argument("--lib", help=argparse.SUPPRESS)  # 测试用：指定其他动态库
    args = ap.parse_args(argv)
    try:
        engine = Engine(args.lib or engine_path(args.engine), args.engine)
        added, kept, dropped = plan(args.project, args.output, engine, args.trace, args.force)
    except PlanError as e:
        print(f"错误：{e}", file=sys.stderr)
        return 1
    except OSError as e:
        print(f"错误：写入失败：{e}", file=sys.stderr)
        return 1
    msg = f"已生成 {added} 条运镜建议（保留原有手动聚焦 {kept} 条），已关闭自动缩放，写入 {args.output}"
    if dropped:
        msg += f"；另有 {dropped} 条建议过短，换算回原始时间后不足 1 毫秒，已忽略"
    print(msg)
    return 0


if __name__ == "__main__":
    sys.exit(main())
