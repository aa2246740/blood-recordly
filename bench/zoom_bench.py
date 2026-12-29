#!/usr/bin/env python3
"""独立的 suggest_zooms 公平基准（Python 3.9 标准库 + ctypes）。

只计时两份发布态动态库导出的 suggest_zooms。输入为确定性、已排序的
间歇点击与约 60 段手动保留区间（毫秒）。计时外核对返回组数、区间不相交、
不与手动区间重叠，以及两引擎输出一致。
"""

from __future__ import annotations

import argparse
import ctypes
import gc
import hashlib
import json
import time
from pathlib import Path
from typing import List, Sequence, Tuple

REPO_ROOT = Path(__file__).resolve().parents[1]
BUILD = REPO_ROOT / ".build"

U32 = ctypes.c_uint32
U32Ptr = ctypes.POINTER(U32)

GAP_MS = 2500
LEAD_MS = 1000
POST_MS = 500
DELAY_CAP_MS = 500
FULL_CLICKS = 10_000
QUICK_CLICKS = 2_000
FULL_ROUNDS = 10
QUICK_ROUNDS = 2
FULL_CALLS = 200
QUICK_CALLS = 3
SAMPLE_N = 10


class ZoomBenchError(RuntimeError):
    """动态库、输入或输出不满足契约时立即失败。"""


def _median(values: Sequence[int]) -> float:
    ordered = sorted(values)
    n = len(ordered)
    if n == 0:
        return 0.0
    mid = n // 2
    if n % 2:
        return float(ordered[mid])
    return (ordered[mid - 1] + ordered[mid]) / 2.0


def _load(name: str, path: Path):
    if not path.is_file():
        raise ZoomBenchError(f"找不到 {name} 动态库：{path}")
    try:
        lib = ctypes.CDLL(str(path))
        fn = lib.suggest_zooms
    except (OSError, AttributeError) as exc:
        raise ZoomBenchError(f"{name} 动态库无法导出 suggest_zooms：{exc}") from exc
    fn.argtypes = [
        U32Ptr,
        ctypes.c_size_t,
        U32Ptr,
        ctypes.c_size_t,
        U32Ptr,
        ctypes.c_size_t,
        U32,
    ]
    fn.restype = ctypes.c_int32
    return fn


def _clicks(n: int, duration: int) -> List[int]:
    """确定性间歇点击：簇内间隔 40ms，簇间间隔 2600ms，坐标落在 0..1000000。"""
    out: List[int] = []
    t = 800
    i = 0
    while i < n:
        cluster = 1 + (i % 5)
        for k in range(cluster):
            if i >= n:
                break
            if t >= duration:
                raise ZoomBenchError("点击时间超出成片时长")
            x = (i * 7919 + k * 104729) % 1_000_001
            y = (i * 6271 + 17) % 1_000_001
            out.extend((t, x, y))
            i += 1
            t += 40
        t += GAP_MS + 100
    return out


def _reserved(duration: int, target: int = 60) -> List[int]:
    """约 60 段已排序、互不相交的左闭右开手动区间。"""
    span = duration // (target + 1)
    width = 1800
    out: List[int] = []
    for i in range(target):
        start = span * (i + 1)
        end = start + width
        if end > duration:
            break
        out.extend((start, end))
    return out


def _reference(clicks: Sequence[int], reserved: Sequence[int], duration: int) -> List[int]:
    """按 .build/zoom.txt 的朴素定义生成期望区间，仅用于计时外核对。"""
    n = len(clicks) // 3
    clusters: List[Tuple[int, int, int, int]] = []
    for i in range(n):
        t, x, y = clicks[3 * i : 3 * i + 3]
        if clusters and t - clusters[-1][1] <= GAP_MS:
            f, _, fx, fy = clusters[-1]
            clusters[-1] = (f, t, fx, fy)
        else:
            clusters.append((t, t, x, y))
    pairs = [(reserved[2 * j], reserved[2 * j + 1]) for j in range(len(reserved) // 2)]
    flat: List[int] = []
    for f, last, fx, fy in clusters:
        if any(f < b and last >= a for a, b in pairs):
            continue
        lo = max((b for _, b in pairs if b <= f), default=0)
        hi = min((a for a, _ in pairs if a > last), default=duration)
        start = max(lo, f - LEAD_MS)
        end = min(hi, last + POST_MS)
        delay = min(DELAY_CAP_MS, max(0, f - start - DELAY_CAP_MS), hi - end)
        flat.extend((start + delay, end + delay, fx, fy))
    return flat


def _check(got: Sequence[int], count: int, expected: Sequence[int], reserved: Sequence[int], duration: int) -> None:
    if count < 0 or count * 4 != len(expected) or list(got[: count * 4]) != list(expected):
        raise ZoomBenchError(f"输出与契约不一致：count={count} expected_regions={len(expected) // 4}")
    prev = 0
    pairs = [(reserved[2 * j], reserved[2 * j + 1]) for j in range(len(reserved) // 2)]
    for i in range(count):
        start, end, x, y = got[4 * i : 4 * i + 4]
        if not (prev <= start < end <= duration and 0 <= x <= 1_000_000 and 0 <= y <= 1_000_000):
            raise ZoomBenchError(f"区间越界或不按起点排序：{[start, end, x, y]}")
        if any(not (end <= a or start >= b) for a, b in pairs):
            raise ZoomBenchError(f"区间与手动保留重叠：{[start, end, x, y]}")
        prev = end


def _buf(values: Sequence[int]) -> ctypes.Array:
    arr = (U32 * len(values))()
    arr[:] = values
    return arr


def _call(fn, clicks, reserved, out, duration: int) -> int:
    return int(
        fn(
            clicks,
            len(clicks),
            reserved,
            len(reserved),
            out,
            len(out),
            duration,
        )
    )


def _time_batch(fn, clicks, reserved, out, duration: int, repeats: int) -> Tuple[int, int]:
    """预分配缓冲上连续调用 repeats 次。返回整段纳秒与最后一次返回值。"""
    stamp = time.perf_counter_ns
    t0 = stamp()
    rc = 0
    for _ in range(repeats):
        rc = _call(fn, clicks, reserved, out, duration)
    return stamp() - t0, rc


def _checksum(values: Sequence[int], n: int) -> str:
    raw = b"".join(int(v).to_bytes(4, "little") for v in values[:n])
    return hashlib.sha256(raw).hexdigest()[:16]


def main() -> int:
    parser = argparse.ArgumentParser(description="suggest_zooms 双引擎基准")
    parser.add_argument("--quick", action="store_true", help="本地烟雾：较少点击与轮次")
    args = parser.parse_args()

    n_clicks = QUICK_CLICKS if args.quick else FULL_CLICKS
    rounds = QUICK_ROUNDS if args.quick else FULL_ROUNDS
    calls = QUICK_CALLS if args.quick else FULL_CALLS
    duration = 86_400_000
    clicks = _buf(_clicks(n_clicks, duration))
    reserved_vals = _reserved(duration)
    reserved = _buf(reserved_vals)
    out_b = (U32 * (4 * n_clicks))()
    out_r = (U32 * (4 * n_clicks))()

    expected = _reference(list(clicks), reserved_vals, duration)
    blood = _load("blood", BUILD / "blood.dylib")
    rust = _load("rust", BUILD / "rust.dylib")

    rc_b = _call(blood, clicks, reserved, out_b, duration)
    rc_r = _call(rust, clicks, reserved, out_r, duration)
    _check(out_b, rc_b, expected, reserved_vals, duration)
    _check(out_r, rc_r, expected, reserved_vals, duration)
    digest = _checksum(out_b, rc_b * 4)
    if digest != _checksum(out_r, rc_r * 4):
        raise ZoomBenchError("两引擎输出校验和不一致")

    # 预热不计时：同样的缓冲与聚合调用次数。
    _time_batch(blood, clicks, reserved, out_b, duration, calls)
    _time_batch(rust, clicks, reserved, out_r, duration, calls)

    blood_ns: List[float] = []
    rust_ns: List[float] = []
    for ridx in range(rounds):
        order = (blood, rust) if ridx % 2 == 0 else (rust, blood)
        buckets = (blood_ns, rust_ns) if ridx % 2 == 0 else (rust_ns, blood_ns)
        outs = (out_b, out_r) if ridx % 2 == 0 else (out_r, out_b)
        for fn, sink, dest in zip(order, buckets, outs):
            gc.collect()
            total_ns, rc = _time_batch(fn, clicks, reserved, dest, duration, calls)
            if rc != rc_b:
                raise ZoomBenchError(f"计时轮返回组数变化：{rc}")
            sink.append(total_ns / calls)
    if _checksum(out_b, rc_b * 4) != digest or _checksum(out_r, rc_r * 4) != digest:
        raise ZoomBenchError("计时后输出被改写")

    summary = {
        "unit": "ns/call",
        "clicks": n_clicks,
        "reserved_spans": len(reserved_vals) // 2,
        "regions": rc_b,
        "rounds": rounds,
        "calls_per_round": calls,
        "checksum": digest,
        "blood_ns": blood_ns[:SAMPLE_N],
        "rust_ns": rust_ns[:SAMPLE_N],
        "blood_median_ns": round(_median(blood_ns), 1),
        "rust_median_ns": round(_median(rust_ns), 1),
    }
    text = json.dumps(summary, separators=(",", ":"), ensure_ascii=True)
    if len(text.encode("utf-8")) >= 1024:
        raise ZoomBenchError(f"摘要超过 1KB：{len(text)} 字节")
    out_path = BUILD / "zoom-summary.json"
    tmp = out_path.with_suffix(".json.tmp")
    tmp.write_text(text + "\n", encoding="utf-8")
    tmp.replace(out_path)
    print(text)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except ZoomBenchError as exc:
        print(f"FAIL: {exc}")
        raise SystemExit(1)
