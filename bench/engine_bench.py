"""双镜发布态引擎纯 render_frame 公平基准（1080p 与 4K，AB/BA 配对交替，零计时内哈希/分配）。"""

from __future__ import annotations

import ctypes
import gc
import hashlib
import time
from typing import Any, Dict, List, Optional, Tuple

from bench.engine_abi import (
    EngineLib,
    buffer_sha256,
    buffers_equal,
    build_representative_trace,
    find_first_pixel_diff,
    generate_synthetic_frame,
    make_state,
    make_u32_buffer,
)
from bench.stats import summarize_paired_rounds, summarize_series


def _time_one_round(
    fn: Any,
    src_seq: List[ctypes.Array],
    dst_buf: ctypes.Array,
    params_seq: List[ctypes.Array],
    state_buf: ctypes.Array,
    n_pixels: int,
    frame_ns: List[int],
) -> Tuple[int, int]:
    """仅计时 render_frame 调用，零哈希、零分配。返回 (round_total_ns, bad_frame_idx)。"""
    ctypes.memset(state_buf, 0, 32)
    c_npix = ctypes.c_size_t(n_pixels)
    c_12 = ctypes.c_size_t(12)
    c_8 = ctypes.c_size_t(8)
    n_frames = len(params_seq)
    perf_ns = time.perf_counter_ns
    bad_idx = -1

    t_round_start = perf_ns()
    for i in range(n_frames):
        t0 = perf_ns()
        rc = fn(src_seq[i], c_npix, dst_buf, c_npix, params_seq[i], c_12, state_buf, c_8)
        t1 = perf_ns()
        frame_ns[i] = t1 - t0
        if rc != 1:
            bad_idx = i
            break
    t_round_end = perf_ns()
    return (t_round_end - t_round_start, bad_idx)


def benchmark_engine_workload(
    label: str,
    w: int,
    h: int,
    blood: EngineLib,
    rust: EngineLib,
    rounds: int,
    frames_per_round: int,
    warmup_frames: int,
    ring_size: int,
    padding_px: int,
    radius_px: int,
) -> Dict[str, Any]:
    """针对单个分辨率执行：预构建原始输入 -> 计时外全帧交叉校验 -> 预热 -> AB/BA 配对计时 -> 计时外复核。"""
    t_prep_start = time.perf_counter()
    n_pixels = w * h

    # 1. 在计时之前一次性准备所有变化输入帧、参数数组与复用缓冲
    unique_frames = [generate_synthetic_frame(w, h, i, alpha_mode="opaque") for i in range(ring_size)]
    src_seq = [unique_frames[i % ring_size] for i in range(frames_per_round)]
    params_seq = build_representative_trace(
        w=w,
        h=h,
        n_frames=frames_per_round,
        fps=30,
        zoom_percent=175,
        padding_px=padding_px,
        radius_px=radius_px,
        smoothing_percent=65,
    )

    dst_b = make_u32_buffer(n_pixels)
    dst_r = make_u32_buffer(n_pixels)
    st_b = make_state()
    st_r = make_state()
    prep_s = round(time.perf_counter() - t_prep_start, 4)

    # 2. 计时外：全序列逐帧逐状态交叉验证，并计算全帧滚动哈希与尾帧校验和
    seq_hash = hashlib.sha256()
    ctypes.memset(st_b, 0, 32)
    ctypes.memset(st_r, 0, 32)
    for i in range(frames_per_round):
        rc_b = blood.call(src_seq[i], dst_b, params_seq[i], st_b)
        rc_r = rust.call(src_seq[i], dst_r, params_seq[i], st_r)
        if rc_b != 1 or rc_r != 1:
            return {
                "workload": label,
                "dims": [w, h],
                "pass": False,
                "error": f"预校验失败 frame={i}: rc blood={rc_b}, rust={rc_r}",
            }
        if [int(x) for x in st_b] != [int(x) for x in st_r]:
            return {
                "workload": label,
                "dims": [w, h],
                "pass": False,
                "error": f"预校验状态不一致 frame={i}: blood={[int(x) for x in st_b]}, rust={[int(x) for x in st_r]}",
            }
        if not buffers_equal(dst_b, dst_r):
            pidx, px, py, vb, vr = find_first_pixel_diff(dst_b, dst_r, w)
            return {
                "workload": label,
                "dims": [w, h],
                "pass": False,
                "error": (
                    f"预校验像素不一致 frame={i} @ ({px},{py}) idx={pidx}: "
                    f"blood=0x{vb:08X}, rust=0x{vr:08X}"
                ),
            }
        seq_hash.update(memoryview(dst_b).cast("B"))

    expected_all_frames_sha256 = seq_hash.hexdigest()
    expected_final_frame_sha256 = buffer_sha256(dst_b)
    expected_final_state = [int(x) for x in st_b]

    # 3. 预热（不计时，确保两个引擎同样完成指令缓存、页面预热与分支预测预热）
    wu_n = min(warmup_frames, frames_per_round)
    wu_scratch = [0] * wu_n
    _time_one_round(blood.render_frame, src_seq[:wu_n], dst_b, params_seq[:wu_n], st_b, n_pixels, wu_scratch)
    _time_one_round(rust.render_frame, src_seq[:wu_n], dst_r, params_seq[:wu_n], st_r, n_pixels, wu_scratch)

    # 4. AB/BA 配对交替正式计时（计时内零哈希、零分配）
    blood_round_ms: List[float] = []
    rust_round_ms: List[float] = []
    blood_frame_ms_all: List[float] = []
    rust_frame_ms_all: List[float] = []
    blood_frame_ms_by_round: List[List[float]] = []
    rust_frame_ms_by_round: List[List[float]] = []
    orders: List[str] = []

    frame_ns_b = [0] * frames_per_round
    frame_ns_r = [0] * frames_per_round

    for r_idx in range(rounds):
        order = "AB" if (r_idx % 2 == 0) else "BA"
        orders.append(order)
        seq_engines = (("blood", "rust") if order == "AB" else ("rust", "blood"))
        round_b_ns = 0
        round_r_ns = 0

        for eng in seq_engines:
            gc.collect()
            if eng == "blood":
                round_b_ns, bad_idx = _time_one_round(
                    blood.render_frame, src_seq, dst_b, params_seq, st_b, n_pixels, frame_ns_b
                )
                if bad_idx != -1:
                    return {
                        "workload": label,
                        "dims": [w, h],
                        "pass": False,
                        "error": f"round={r_idx} blood frame={bad_idx} 返回非 1",
                    }
            else:
                round_r_ns, bad_idx = _time_one_round(
                    rust.render_frame, src_seq, dst_r, params_seq, st_r, n_pixels, frame_ns_r
                )
                if bad_idx != -1:
                    return {
                        "workload": label,
                        "dims": [w, h],
                        "pass": False,
                        "error": f"round={r_idx} rust frame={bad_idx} 返回非 1",
                    }

        # 计时外：复核每轮尾帧哈希与最终状态，防止运行时静默破坏或非确定性行为
        hash_b = buffer_sha256(dst_b)
        hash_r = buffer_sha256(dst_r)
        if hash_b != expected_final_frame_sha256 or hash_r != expected_final_frame_sha256:
            return {
                "workload": label,
                "dims": [w, h],
                "pass": False,
                "error": (
                    f"round={r_idx} 尾帧校验和不匹配 expected={expected_final_frame_sha256[:12]}, "
                    f"blood={hash_b[:12]}, rust={hash_r[:12]}"
                ),
            }
        if [int(x) for x in st_b] != expected_final_state or [int(x) for x in st_r] != expected_final_state:
            return {
                "workload": label,
                "dims": [w, h],
                "pass": False,
                "error": f"round={r_idx} 尾帧状态与预校验不匹配",
            }

        blood_round_ms.append(round_b_ns / 1_000_000.0)
        rust_round_ms.append(round_r_ns / 1_000_000.0)
        b_f_ms = [round(ns / 1_000_000.0, 4) for ns in frame_ns_b]
        r_f_ms = [round(ns / 1_000_000.0, 4) for ns in frame_ns_r]
        blood_frame_ms_by_round.append(b_f_ms)
        rust_frame_ms_by_round.append(r_f_ms)
        blood_frame_ms_all.extend(b_f_ms)
        rust_frame_ms_all.extend(r_f_ms)

    b_round_stats = summarize_series(blood_round_ms)
    r_round_stats = summarize_series(rust_round_ms)
    b_frame_stats = summarize_series(blood_frame_ms_all)
    r_frame_stats = summarize_series(rust_frame_ms_all)
    paired = summarize_paired_rounds(blood_round_ms, rust_round_ms, orders)

    b_fps_median = round(1000.0 / b_frame_stats["median"], 2) if b_frame_stats["median"] > 0 else 0.0
    r_fps_median = round(1000.0 / r_frame_stats["median"], 2) if r_frame_stats["median"] > 0 else 0.0
    b_fps_round = (
        round((frames_per_round * 1000.0) / b_round_stats["median"], 2)
        if b_round_stats["median"] > 0
        else 0.0
    )
    r_fps_round = (
        round((frames_per_round * 1000.0) / r_round_stats["median"], 2)
        if r_round_stats["median"] > 0
        else 0.0
    )

    return {
        "workload": label,
        "dims": [w, h],
        "pixels_per_frame": n_pixels,
        "pass": True,
        "config": {
            "paired_rounds": rounds,
            "frames_per_round": frames_per_round,
            "total_timed_frames_per_engine": rounds * frames_per_round,
            "warmup_frames_per_engine": wu_n,
            "input_ring_frames": ring_size,
            "padding_px": padding_px,
            "radius_px": radius_px,
            "zoom_percent": 175,
            "smoothing_percent": 65,
            "prep_s": prep_s,
        },
        "checksums": {
            "all_frames_sha256": expected_all_frames_sha256,
            "final_frame_sha256": expected_final_frame_sha256,
            "final_state": expected_final_state,
            "exact_match": True,
        },
        "orders": orders,
        "blood": {
            "round_ms_summary": b_round_stats,
            "per_frame_ms_summary": b_frame_stats,
            "effective_fps_from_round_median": b_fps_round,
            "effective_fps_from_frame_median": b_fps_median,
            "raw_round_ms": [round(x, 4) for x in blood_round_ms],
            "raw_per_frame_ms_by_round": blood_frame_ms_by_round,
        },
        "rust": {
            "round_ms_summary": r_round_stats,
            "per_frame_ms_summary": r_frame_stats,
            "effective_fps_from_round_median": r_fps_round,
            "effective_fps_from_frame_median": r_fps_median,
            "raw_round_ms": [round(x, 4) for x in rust_round_ms],
            "raw_per_frame_ms_by_round": rust_frame_ms_by_round,
        },
        "comparison": paired,
    }


def run_engine_benchmarks(
    blood: EngineLib,
    rust: EngineLib,
    quick: bool = False,
    rounds_override: Optional[int] = None,
    frames_override: Optional[int] = None,
) -> Dict[str, Any]:
    """运行 1080p 与 4K 引擎纯算力基准测试。"""
    t0 = time.perf_counter()
    if quick:
        specs = [
            ("1080p", 1920, 1080, 2, 12, 4, 4, 32, 20),
            ("4k", 3840, 2160, 2, 6, 2, 3, 64, 40),
        ]
    else:
        specs = [
            ("1080p", 1920, 1080, 10, 90, 15, 12, 32, 20),
            ("4k", 3840, 2160, 8, 90, 10, 6, 64, 40),
        ]

    workloads: List[Dict[str, Any]] = []
    for label, w, h, default_rounds, default_frames, wu, ring, pad, rad in specs:
        r = rounds_override if rounds_override is not None else default_rounds
        f = frames_override if frames_override is not None else default_frames
        res = benchmark_engine_workload(
            label=label,
            w=w,
            h=h,
            blood=blood,
            rust=rust,
            rounds=r,
            frames_per_round=f,
            warmup_frames=wu,
            ring_size=ring,
            padding_px=pad,
            radius_px=rad,
        )
        workloads.append(res)

    all_pass = all(wl.get("pass", False) for wl in workloads)
    return {
        "pass": all_pass,
        "elapsed_s": round(time.perf_counter() - t0, 4),
        "workloads": workloads,
    }
