#!/usr/bin/env python3
"""在同一台 Mac 比较 Recordly、Blood、Rust 的单片段点击运镜建议。"""
from __future__ import annotations

import argparse
import ctypes as ct
import hashlib
import json
import platform
import statistics
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
BUILD = ROOT / ".build"
SUMMARY = BUILD / "baseline-summary.json"
REVISION = "371804f9f50fb5f469c463f513426c36a3a0ee38"
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT))
from bench import zoom_bench as zoom  # 复用既有输入、ABI 声明及计时外的契约核对。


def native_timer():
    library = BUILD / "baseline-batch.dylib"
    subprocess.run(["cc", "-O2", "-dynamiclib", str(HERE / "batch.c"), "-o", str(library)],
                   check=True)
    timer = ct.CDLL(str(library)).measure_batch
    timer.restype = ct.c_uint64
    timer.argtypes = [ct.c_void_p, zoom.U32Ptr, ct.c_size_t, zoom.U32Ptr, ct.c_size_t,
                      zoom.U32Ptr, ct.c_size_t, zoom.U32, ct.c_int32, ct.c_uint]
    return timer


def send(node, obj):
    print(json.dumps(obj, separators=(",", ":")), file=node.stdin, flush=True)


def benchmark(node, timer, engines, fixture, rounds, calls):
    clicks, reserved, duration = fixture
    expected = zoom._reference(clicks, reserved, duration)
    count = len(expected) // 4
    send(node, dict(clicks=clicks, reserved=reserved, duration=duration))
    src, spans = zoom._buf(clicks), zoom._buf(reserved)
    out = (zoom.U32 * (4 * (len(clicks) // 3)))()

    def measure(name, repeats):
        if name in engines:
            ns = timer(engines[name], src, len(src), spans, len(spans), out, len(out),
                       duration, count, repeats)
            if not ns:
                raise RuntimeError(f"{name} 返回的片段数不符，预期 {count}")
            actual = out[:len(expected)]
        else:
            send(node, dict(mode=name, calls=repeats, count=count))
            line = node.stdout.readline()
            if not line:
                raise RuntimeError("Node 运行中断，请检查上面的错误和 Node 版本")
            response = json.loads(line)
            ns, actual = response["ns"], response["out"]
        if actual != expected:
            for i in range(0, max(len(expected), len(actual)), 4):
                if expected[i:i+4] != actual[i:i+4]:
                    raise RuntimeError(f"{name} 第 {i//4+1} 段不一致，"
                                       f"预期 {expected[i:i+4]}，实际 {actual[i:i+4]}")
        return ns

    # 完整入口和候选点击入口都先与两库逐段对齐。只在计时外核对每批最终的全部值。
    for name in calls:
        measure(name, 1)
    if not rounds:
        return
    for name, repeats in calls.items():
        measure(name, repeats)
    samples = {name: [] for name in calls}
    order = list(calls)
    for _ in range(rounds):
        for name in order:
            samples[name].append(measure(name, calls[name]))
        order = order[1:] + order[:1]

    medians = {name: statistics.median(times) / calls[name] for name, times in samples.items()}
    result = dict(clicks=len(clicks)//3, reserved_spans=len(reserved)//2, duration_ms=duration,
                  regions=count, match=True, checksum=zoom._checksum(expected, len(expected)),
                  rounds=rounds, calls_per_round=calls, batch_ns=samples,
                  median_ns={k: round(v, 2) for k, v in medians.items()})
    # 原版完整入口多做了遥测处理，不拿它作倍数的分子。
    if len(clicks) // 3 == zoom.FULL_CLICKS:
        result["speedup_vs_prepared"] = {
            name: round(medians["prepared"] / medians[name], 3) for name in engines
        }
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--quick", action="store_true", help="只跑小样本，检查流程，不报倍数")
    quick = parser.parse_args().quick
    BUILD.mkdir(exist_ok=True)
    SUMMARY.unlink(missing_ok=True)
    engines = {name: zoom._load(name, BUILD / f"{name}.dylib") for name in ("blood", "rust")}
    timer = native_timer()
    version = subprocess.check_output(["node", "--version"], text=True).strip()
    if quick:
        clicks = zoom._clicks(128, 86_400_000)
        duration = clicks[-3] + 220
        reserved = zoom._reserved(duration, 3)
        rounds, calls = 3, dict(entry=2, prepared=5, blood=20, rust=20)
    else:
        duration = 86_400_000
        clicks = zoom._clicks(zoom.FULL_CLICKS, duration)
        reserved = zoom._reserved(duration)
        rounds, calls = 7, dict(entry=2, prepared=16, blood=500, rust=500)

    command = ["node", "--disable-warning=ExperimentalWarning", str(HERE / "recordly.mjs")]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as node:
        # 首尾截断、合并阈值的两侧、手动区间排除及边界相接。
        edge = ([0, 0, 1000000, 2500, 8, 1, 5001, 2, 7, 8000, 100, 99, 11000, 3, 6],
                [3000, 5001, 7900, 9000], 11100)
        benchmark(node, timer, engines, edge, 0, calls)
        result = benchmark(node, timer, engines, (clicks, reserved, duration), rounds, calls)
        node.stdin.close()
        if node.wait():
            raise RuntimeError("Node 未正常退出")
    summary = dict(mode="quick" if quick else "full", upstream=REVISION, node=version,
                   macos=platform.mac_ver()[0], arch=platform.machine(),
                   cpu=subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"],
                                               text=True).strip(),
                   dylib_sha256={k: hashlib.sha256((BUILD / f"{k}.dylib").read_bytes()).hexdigest()[:16]
                                 for k in engines}, ramp_ms=250, **result)
    text = json.dumps(summary, separators=(",", ":"))
    SUMMARY.write_text(text + "\n", encoding="utf-8")
    print(text)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(f"基准未完成，不报告提速。{error}")
