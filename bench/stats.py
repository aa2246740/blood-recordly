"""基准统计计算与配对差异分析（仅使用 Python 3.9+ 标准库）。"""

from __future__ import annotations

import math
import statistics
from typing import Any, Dict, List, Sequence


def percentile(sorted_vals: Sequence[float], p: float) -> float:
    """线性插值分位数（R-7 / NumPy 默认口径），p 取 0..100。"""
    n = len(sorted_vals)
    if n == 0:
        return 0.0
    if n == 1:
        return float(sorted_vals[0])
    pos = (p / 100.0) * (n - 1)
    lo = int(math.floor(pos))
    hi = int(math.ceil(pos))
    if lo == hi:
        return float(sorted_vals[lo])
    frac = pos - lo
    return float(sorted_vals[lo] * (1.0 - frac) + sorted_vals[hi] * frac)


def summarize_series(values: Sequence[float]) -> Dict[str, Any]:
    """返回完整分散度与稳健统计量（中位数、p95、IQR、MAD、CV 等）。"""
    n = len(values)
    if n == 0:
        return {
            "count": 0,
            "min": 0.0,
            "max": 0.0,
            "mean": 0.0,
            "stdev": 0.0,
            "cv_pct": 0.0,
            "median": 0.0,
            "p25": 0.0,
            "p75": 0.0,
            "iqr": 0.0,
            "p95": 0.0,
            "p99": 0.0,
            "mad": 0.0,
        }
    s = sorted(float(v) for v in values)
    mean_v = statistics.fmean(s)
    stdev_v = statistics.stdev(s) if n >= 2 else 0.0
    med = percentile(s, 50.0)
    p25 = percentile(s, 25.0)
    p75 = percentile(s, 75.0)
    p95 = percentile(s, 95.0)
    p99 = percentile(s, 99.0)
    abs_devs = sorted(abs(v - med) for v in s)
    mad = percentile(abs_devs, 50.0)
    cv_pct = (stdev_v / mean_v * 100.0) if mean_v > 0.0 else 0.0
    return {
        "count": n,
        "min": round(s[0], 6),
        "max": round(s[-1], 6),
        "mean": round(mean_v, 6),
        "stdev": round(stdev_v, 6),
        "cv_pct": round(cv_pct, 3),
        "median": round(med, 6),
        "p25": round(p25, 6),
        "p75": round(p75, 6),
        "iqr": round(p75 - p25, 6),
        "p95": round(p95, 6),
        "p99": round(p99, 6),
        "mad": round(mad, 6),
    }


def summarize_paired_rounds(
    blood_vals: Sequence[float],
    rust_vals: Sequence[float],
    orders: Sequence[str],
) -> Dict[str, Any]:
    """对 AB/BA 配对轮次计算速度比、区间离散度与顺序敏感度，避免武断下结论。"""
    if len(blood_vals) != len(rust_vals) or len(blood_vals) != len(orders):
        raise ValueError("blood_vals, rust_vals, and orders must have identical lengths")
    n = len(blood_vals)
    if n == 0:
        raise ValueError("Cannot summarize empty paired rounds")

    b_over_r: List[float] = []
    r_over_b: List[float] = []
    ab_ratios: List[float] = []
    ba_ratios: List[float] = []
    blood_faster = 0
    rust_faster = 0
    ties = 0

    for b, r, order in zip(blood_vals, rust_vals, orders):
        ratio_br = (b / r) if r > 0.0 else float("inf")
        ratio_rb = (r / b) if b > 0.0 else float("inf")
        b_over_r.append(ratio_br)
        r_over_b.append(ratio_rb)
        if order == "AB":
            ab_ratios.append(ratio_br)
        elif order == "BA":
            ba_ratios.append(ratio_br)
        if b < r:
            blood_faster += 1
        elif r < b:
            rust_faster += 1
        else:
            ties += 1

    b_summary = summarize_series(blood_vals)
    r_summary = summarize_series(rust_vals)
    br_summary = summarize_series(b_over_r)
    rb_summary = summarize_series(r_over_b)

    ratio_of_medians_br = (
        round(b_summary["median"] / r_summary["median"], 6)
        if r_summary["median"] > 0.0
        else None
    )
    ratio_of_medians_rb = (
        round(r_summary["median"] / b_summary["median"], 6)
        if b_summary["median"] > 0.0
        else None
    )

    ab_med = round(percentile(sorted(ab_ratios), 50.0), 6) if ab_ratios else None
    ba_med = round(percentile(sorted(ba_ratios), 50.0), 6) if ba_ratios else None
    order_drift_pct = None
    if ab_med is not None and ba_med is not None and (ab_med + ba_med) > 0.0:
        order_drift_pct = round(abs(ab_med - ba_med) / ((ab_med + ba_med) / 2.0) * 100.0, 3)

    max_cv = max(b_summary["cv_pct"], r_summary["cv_pct"])
    med_br = br_summary["median"]
    straddles_one = br_summary["min"] <= 1.0 <= br_summary["max"]
    iqr_straddles_one = br_summary["p25"] <= 1.0 <= br_summary["p75"]

    notes: List[str] = []
    if iqr_straddles_one or abs(med_br - 1.0) < 0.03:
        notes.append("本负载下两引擎耗时接近或四分位区间跨越 1.0x，差异在噪声范围内")
    elif straddles_one:
        notes.append("配对全区间跨越 1.0x，单轮存在交替领先，结论仅反映中位趋势")
    else:
        notes.append("本负载所有配对轮次方向一致，但仅代表当前分辨率与测试路径，不外推为通用胜负")
    if max_cv >= 8.0:
        notes.append(f"单引擎轮次波动偏高（最大 CV={max_cv:.1f}%），可能受系统调度或热节流影响")
    if order_drift_pct is not None and order_drift_pct >= 5.0:
        notes.append(f"AB/BA 顺序差异达 {order_drift_pct:.1f}%，存在一定缓存或温度漂移")

    return {
        "paired_rounds": n,
        "blood_over_rust": {
            "median_of_paired_ratios": br_summary["median"],
            "ratio_of_medians": ratio_of_medians_br,
            "min": br_summary["min"],
            "max": br_summary["max"],
            "p25": br_summary["p25"],
            "p75": br_summary["p75"],
            "iqr": br_summary["iqr"],
            "raw_ratios": [round(x, 6) for x in b_over_r],
        },
        "rust_over_blood": {
            "median_of_paired_ratios": rb_summary["median"],
            "ratio_of_medians": ratio_of_medians_rb,
            "min": rb_summary["min"],
            "max": rb_summary["max"],
            "p25": rb_summary["p25"],
            "p75": rb_summary["p75"],
            "iqr": rb_summary["iqr"],
            "raw_ratios": [round(x, 6) for x in r_over_b],
        },
        "round_wins": {
            "blood_faster": blood_faster,
            "rust_faster": rust_faster,
            "ties": ties,
        },
        "order_check": {
            "ab_median_blood_over_rust": ab_med,
            "ba_median_blood_over_rust": ba_med,
            "order_drift_pct": order_drift_pct,
        },
        "variability_note": "；".join(notes),
    }
