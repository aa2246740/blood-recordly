#!/usr/bin/env python3
"""只用 Python 标准库复算三份摘要。无需 Mac、编译器或原始视频。"""

import argparse
import json
from pathlib import Path
from statistics import median


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def compare(label, b, r, samples_b, samples_r):
    wins_b = sum(x < y for x, y in zip(samples_b, samples_r))
    wins_r = sum(x > y for x, y in zip(samples_b, samples_r))
    faster, wins = ("Blood", wins_b) if b < r else ("Rust", wins_r)
    delta = 100 * (1 - min(b, r) / max(b, r))
    verdict = "两版耗时接近" if delta < 3 or wins <= len(samples_b) / 2 else f"{faster} 耗时较短"
    return (f"{label}　{verdict}，中位耗时相差 {delta:.1f}%。"
            f"按整轮计 Blood 赢 {wins_b} 轮，Rust 赢 {wins_r} 轮，共 {len(samples_b)} 轮。")


def report(folder):
    def load(name):
        return json.loads((folder / name).read_text(encoding="utf-8"))

    s = load("bench-summary.json")
    z = load("zoom-summary.json")
    base = load("baseline-summary.json")
    require(s["mode"] == base["mode"] == "full", "请使用三份正式测试摘要")
    require(s["pass"] and s["correctness"]["pass"] and base["match"], "存在未通过的测试")
    require(z["clicks"] == base["clicks"] == 10000 and z["checksum"] == base["checksum"]
            and z["regions"] == base["regions"], "点击输入或运镜结果不匹配")
    lines = []
    for engine in ("blood", "rust"):
        require(s["dylibs"][engine]["sha256"] == base["dylib_sha256"][engine],
                f"{engine} 两次测试的动态库不同")
        samples = z[engine + "_ns"]
        require(len(samples) == z["rounds"] == 10 and
                round(median(samples), 1) == z[engine + "_median_ns"], "运镜中位数不匹配")
    require(len(s["workloads"]) == 3, "缺少画面或成片测试")
    for name, w in s["workloads"].items():
        video = name.startswith("e2e/")
        require(w["pass"] and w["exact"] and (not video or w["audio_ok"]), f"{name} 结果不一致")
        values = w["raw_round_s" if video else "raw_round_ms"]
        key = "med_s" if video else "frame_med_ms"
        b, r = values["blood"], values["rust"]
        require(len(b) == len(r) == w["rounds"] and w["orders"] == ["AB", "BA"] * (len(b) // 2),
                f"{name} 配对轮次不完整")
        # 单帧中位数不能用每轮的总耗时还原。这里只复核整轮中位数，容许摘要舍入。
        for engine, raw in values.items():
            expected = w[engine]["med_s" if video else "round_med_ms"]
            require(abs(median(raw) - expected) <= (0.0011 if video else 0.011),
                    f"{name} 的 {engine} 整轮中位数不匹配")
        lines.append(compare(name, w["blood"][key], w["rust"][key], b, r))
    lines.append(compare("运镜规划", z["blood_median_ns"], z["rust_median_ns"],
                         z["blood_ns"], z["rust_ns"]))
    ns = {}
    for name, raw in base["batch_ns"].items():
        require(len(raw) == base["rounds"], f"{name} 分组测试轮次不完整")
        ns[name] = median(raw) / base["calls_per_round"][name]
        require(round(ns[name], 2) == base["median_ns"][name], f"{name} 分组中位数不匹配")
    for name in ("blood", "rust"):
        ratio = ns["prepared"] / ns[name]
        require(round(ratio, 3) == base["speedup_vs_prepared"][name], "分组倍数不匹配")
        lines.append(f"只计已整理点击后的分组和排期，{name.title()} 的速度为原版的 {ratio:.1f} 倍。")
    return lines


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", nargs="?", type=Path, default=Path(".build"))
    try:
        print(*report(parser.parse_args().folder), sep="\n")
    except (OSError, ValueError, KeyError, TypeError, ZeroDivisionError) as exc:
        raise SystemExit(f"未能复算。{exc}")
