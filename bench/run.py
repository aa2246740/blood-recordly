#!/usr/bin/env python3
"""双镜（Blood vs Rust）正确性交叉验证与性能基准总入口。

用法：
    python3 bench/run.py --quick   # 快速小规模烟雾校验与短基准
    python3 bench/run.py           # 完整正确性 + 1080p/4K 引擎基准 + 3s 1080p 端到端基准
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

# 允许直接以 `python3 bench/run.py` 从仓库根目录或任意目录调用
REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from bench.correctness import run_correctness_suite
from bench.e2e_bench import run_e2e_benchmark
from bench.engine_abi import EngineLib, EngineLoadError
from bench.engine_bench import run_engine_benchmarks
from bench.sysinfo import (
    collect_artifact_info,
    collect_compiler_info,
    collect_git_info,
    collect_machine_info,
    utc_timestamp_iso,
)


def _atomic_write_json(path: Path, payload: Dict[str, Any], compact: bool = False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.with_name(f".{path.name}.tmp.{os.getpid()}")
    if compact:
        text = json.dumps(payload, ensure_ascii=False, separators=(",", ":")) + "\n"
    else:
        text = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
    tmp_path.write_text(text, encoding="utf-8")
    os.replace(tmp_path, path)


def _sanitize_for_summary(text: Optional[str]) -> Optional[str]:
    """移除错误消息中可能出现的本机绝对路径，避免写入脱敏摘要。"""
    if text is None:
        return None
    cleaned = text.replace(str(REPO_ROOT) + os.sep, "").replace(str(REPO_ROOT), ".")
    home = os.path.expanduser("~")
    if home and home != "~":
        cleaned = cleaned.replace(home, "~")
    return cleaned


def _build_compact_summary(report: Dict[str, Any]) -> Dict[str, Any]:
    """构建 <=4KB 的脱敏可附带摘要（无绝对本机路径、无私有数据）。"""
    git_info = report.get("git", {})
    mach = report.get("machine", {})
    comp = report.get("compilers", {})
    arts = report.get("artifacts", {})

    summary: Dict[str, Any] = {
        "schema": "duojing-bench-summary/v1",
        "mode": report.get("mode"),
        "ts": report.get("timestamp_utc"),
        "pass": report.get("overall_pass", False),
        "total_s": report.get("total_elapsed_s"),
        "git": {
            "sha": git_info.get("sha"),
            "branch": git_info.get("branch"),
            "dirty": git_info.get("dirty"),
        },
        "machine": {
            "os": f"{'macOS' if mach.get('os') == 'Darwin' else mach.get('os', '')} {mach.get('macos_product_version', '')}".strip(),
            "build": mach.get("macos_build_version"),
            "arch": mach.get("arch"),
            "cpu": mach.get("cpu_brand"),
            "cores": mach.get("cpu_count"),
            "ram_gb": (
                round(mach["memory_bytes"] / (1024 ** 3), 1)
                if isinstance(mach.get("memory_bytes"), int)
                else None
            ),
            "py": mach.get("python_version"),
        },
        "compilers": {
            "blood": (comp.get("blood") or {}).get("version"),
            "rustc": (comp.get("rust") or {}).get("rustc_version"),
            "ffmpeg": (comp.get("ffmpeg") or {}).get("version"),
        },
        "dylibs": {
            name: {
                "bytes": (arts.get(name) or {}).get("size_bytes"),
                "sha256": ((arts.get(name) or {}).get("sha256") or "")[:16] or None,
            }
            for name in ("blood", "rust")
        },
    }

    corr = report.get("correctness")
    if isinstance(corr, dict):
        summary["correctness"] = {
            "pass": corr.get("pass", False),
            "cases": f"{corr.get('cases_passed', 0)}/{corr.get('cases_total', 0)}",
            "frames": corr.get("frames_verified", 0),
            "oracle_frames": corr.get("oracle_frames_verified", 0),
            "invalid": corr.get("invalid_cases_verified", 0),
            "pixels": corr.get("pixels_verified", 0),
            "sha256": (corr.get("aggregate_checksum_sha256") or "")[:16] or None,
        }

    workloads: Dict[str, Any] = {}
    eng = report.get("engine_bench")
    if isinstance(eng, dict):
        for wl in eng.get("workloads", []):
            key = f"engine/{wl.get('workload', 'unknown')}"
            if not wl.get("pass"):
                workloads[key] = {"pass": False, "error": _sanitize_for_summary(wl.get("error"))}
                continue
            cfg = wl["config"]
            b_r = wl["blood"]["round_ms_summary"]
            r_r = wl["rust"]["round_ms_summary"]
            b_f = wl["blood"]["per_frame_ms_summary"]
            r_f = wl["rust"]["per_frame_ms_summary"]
            br = wl["comparison"]["blood_over_rust"]
            workloads[key] = {
                "pass": True,
                "unit_round": "ms",
                "unit_frame": "ms/frame",
                "rounds": cfg["paired_rounds"],
                "frames_per_round": cfg["frames_per_round"],
                "orders": wl["orders"],
                "raw_round_ms": {
                    "blood": [round(x, 2) for x in wl["blood"]["raw_round_ms"]],
                    "rust": [round(x, 2) for x in wl["rust"]["raw_round_ms"]],
                },
                "blood": {
                    "round_med_ms": round(b_r["median"], 2),
                    "frame_med_ms": round(b_f["median"], 3),
                    "frame_p95_ms": round(b_f["p95"], 3),
                    "cv_pct": round(b_r["cv_pct"], 2),
                    "fps": wl["blood"]["effective_fps_from_round_median"],
                },
                "rust": {
                    "round_med_ms": round(r_r["median"], 2),
                    "frame_med_ms": round(r_f["median"], 3),
                    "frame_p95_ms": round(r_f["p95"], 3),
                    "cv_pct": round(r_r["cv_pct"], 2),
                    "fps": wl["rust"]["effective_fps_from_round_median"],
                },
                "ratio_b_over_r": {
                    "paired_med": round(br["median_of_paired_ratios"], 4),
                    "of_medians": round(br["ratio_of_medians"], 4) if br["ratio_of_medians"] is not None else None,
                    "min": round(br["min"], 4),
                    "max": round(br["max"], 4),
                },
                "sha256": wl["checksums"]["all_frames_sha256"][:16],
                "exact": wl["checksums"]["exact_match"],
            }

    e2e = report.get("e2e_bench")
    if isinstance(e2e, dict):
        key = f"e2e/{e2e.get('workload', 'unknown')}"
        if not e2e.get("pass"):
            workloads[key] = {"pass": False, "error": _sanitize_for_summary(e2e.get("error"))}
        else:
            cfg = e2e["config"]
            b_s = e2e["blood"]["round_s_summary"]
            r_s = e2e["rust"]["round_s_summary"]
            br = e2e["comparison"]["blood_over_rust"]
            ver = e2e["verification"]
            workloads[key] = {
                "pass": True,
                "unit_round": "s",
                "rounds": cfg["paired_rounds"],
                "duration_s": cfg["duration_s"],
                "frames": ver["decoded_frame_count"],
                "orders": e2e["orders"],
                "raw_round_s": {
                    "blood": [round(x, 3) for x in e2e["blood"]["raw_round_s"]],
                    "rust": [round(x, 3) for x in e2e["rust"]["raw_round_s"]],
                },
                "blood": {
                    "med_s": round(b_s["median"], 3),
                    "p95_s": round(b_s["p95"], 3),
                    "iqr_s": round(b_s["iqr"], 3),
                    "cv_pct": round(b_s["cv_pct"], 2),
                },
                "rust": {
                    "med_s": round(r_s["median"], 3),
                    "p95_s": round(r_s["p95"], 3),
                    "iqr_s": round(r_s["iqr"], 3),
                    "cv_pct": round(r_s["cv_pct"], 2),
                },
                "ratio_b_over_r": {
                    "paired_med": round(br["median_of_paired_ratios"], 4),
                    "of_medians": round(br["ratio_of_medians"], 4) if br["ratio_of_medians"] is not None else None,
                    "min": round(br["min"], 4),
                    "max": round(br["max"], 4),
                },
                "video_sha256": ver["decoded_video_sha256"][:16],
                "audio_sha256": ver["decoded_audio_sha256"][:16],
                "audio_ok": ver["all_rounds_audio_present"] and ver["all_rounds_audio_hash_match"],
                "exact": ver["all_rounds_video_hash_exact_blood_vs_rust"],
            }

    summary["workloads"] = workloads
    if report.get("fatal_error"):
        summary["fatal_error"] = _sanitize_for_summary(report["fatal_error"])
    return summary


def _print_compact_lines(report: Dict[str, Any], out_json: Path, summary_json: Path) -> None:
    git_i = report["git"]
    mach = report["machine"]
    dirty_tag = "dirty" if git_i.get("dirty") else ("clean" if git_i.get("dirty") is False else "unknown")
    print(
        f"[双镜基准] mode={report['mode']} sha={git_i['short_sha']}({dirty_tag}) "
        f"machine={mach['cpu_brand']} (macOS {mach['macos_product_version']} {mach['arch']})"
    )

    if report.get("fatal_error"):
        print(f"bootstrap     FAIL  {report['fatal_error']}")

    corr = report.get("correctness")
    if isinstance(corr, dict):
        st = "PASS" if corr.get("pass") else "FAIL"
        sha_short = (corr.get("aggregate_checksum_sha256") or "")[:12]
        print(
            f"correctness   {st:4s}  cases={corr.get('cases_passed', 0)}/{corr.get('cases_total', 0)} "
            f"frames={corr.get('frames_verified', 0)} oracle={corr.get('oracle_frames_verified', 0)} "
            f"invalid={corr.get('invalid_cases_verified', 0)} pixels={corr.get('pixels_verified', 0)} "
            f"sha256={sha_short}"
        )
        if not corr.get("pass"):
            for s in corr.get("suites", []):
                if not s.get("pass"):
                    err = s.get("error") or "; ".join(s.get("failures", [])[:3])
                    print(f"  [失败详情] {s.get('name')}: {err}", file=sys.stderr)

    eng = report.get("engine_bench")
    if isinstance(eng, dict):
        for wl in eng.get("workloads", []):
            label = f"engine/{wl.get('workload', '?')}"
            if not wl.get("pass"):
                print(f"{label:13s} FAIL  {wl.get('error', 'unknown error')}")
                continue
            cfg = wl["config"]
            bf = wl["blood"]["per_frame_ms_summary"]
            rf = wl["rust"]["per_frame_ms_summary"]
            br_r = wl["blood"]["round_ms_summary"]
            rr_r = wl["rust"]["round_ms_summary"]
            comp = wl["comparison"]["blood_over_rust"]
            bfps = wl["blood"]["effective_fps_from_round_median"]
            rfps = wl["rust"]["effective_fps_from_round_median"]
            print(
                f"{label:13s} PASS  rounds={cfg['paired_rounds']}x{cfg['frames_per_round']}f "
                f"blood={bf['median']:.2f}ms(p95={bf['p95']:.2f},CV={br_r['cv_pct']:.1f}%) "
                f"rust={rf['median']:.2f}ms(p95={rf['p95']:.2f},CV={rr_r['cv_pct']:.1f}%) "
                f"ratio(B/R)={comp['median_of_paired_ratios']:.3f}x[{comp['min']:.3f}-{comp['max']:.3f}] "
                f"fps={bfps:.0f}/{rfps:.0f} match=exact"
            )

    e2e = report.get("e2e_bench")
    if isinstance(e2e, dict):
        label = f"e2e/{e2e.get('workload', '?')}"
        if not e2e.get("pass"):
            print(f"{label:13s} FAIL  {e2e.get('error', 'unknown error')}")
        else:
            cfg = e2e["config"]
            bs = e2e["blood"]["round_s_summary"]
            rs = e2e["rust"]["round_s_summary"]
            comp = e2e["comparison"]["blood_over_rust"]
            ver = e2e["verification"]
            print(
                f"{label:13s} PASS  rounds={cfg['paired_rounds']}x{cfg['duration_s']:.1f}s "
                f"blood={bs['median']:.3f}s(p95={bs['p95']:.3f},CV={bs['cv_pct']:.1f}%) "
                f"rust={rs['median']:.3f}s(p95={rs['p95']:.3f},CV={rs['cv_pct']:.1f}%) "
                f"ratio(B/R)={comp['median_of_paired_ratios']:.3f}x[{comp['min']:.3f}-{comp['max']:.3f}] "
                f"frames={ver['decoded_frame_count']} audio=ok video_hash=exact"
            )

    res_tag = "PASS" if report.get("overall_pass") else "FAIL"
    rel_out = os.path.relpath(out_json, REPO_ROOT) if out_json.is_absolute() else str(out_json)
    rel_sum = os.path.relpath(summary_json, REPO_ROOT) if summary_json.is_absolute() else str(summary_json)
    print(f"RESULT: {res_tag} (report={rel_out}, summary={rel_sum}, total={report['total_elapsed_s']:.2f}s)")


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="双镜（Blood vs Rust）正确性验证与性能基准套件"
    )
    parser.add_argument(
        "--quick",
        action="store_true",
        help="快速小规模烟雾模式（短轮次、小端到端片段），用于快速开发自检",
    )
    parser.add_argument(
        "--out",
        default=".build/bench.json",
        help="完整 JSON 报告输出路径（默认 .build/bench.json）",
    )
    parser.add_argument(
        "--summary-out",
        default=".build/bench-summary.json",
        help="精简脱敏摘要 JSON 输出路径（<=4KB，默认 .build/bench-summary.json）",
    )
    parser.add_argument(
        "--blood-dylib",
        default=".build/blood.dylib",
        help="Blood 发布态动态库路径（默认 .build/blood.dylib）",
    )
    parser.add_argument(
        "--rust-dylib",
        default=".build/rust.dylib",
        help="Rust 发布态动态库路径（默认 .build/rust.dylib）",
    )
    parser.add_argument(
        "--only",
        choices=("all", "correctness", "engine", "e2e"),
        default="all",
        help="选择执行阶段（默认 all：正确性 + 引擎纯算力 + 端到端）",
    )
    parser.add_argument(
        "--rounds-engine",
        type=int,
        default=None,
        help="覆盖引擎基准配对轮数（完整模式默认 1080p=10、4K=8）",
    )
    parser.add_argument(
        "--frames-engine",
        type=int,
        default=None,
        help="覆盖引擎基准每轮帧数（完整模式默认 90）",
    )
    parser.add_argument(
        "--rounds-e2e",
        type=int,
        default=None,
        help="覆盖端到端基准配对轮数（完整模式默认 6）",
    )
    return parser.parse_args(argv)


def _resolve_repo_path(p: str) -> Path:
    path = Path(p)
    return path if path.is_absolute() else (REPO_ROOT / path)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(argv)
    t_start = time.perf_counter()

    blood_path = _resolve_repo_path(args.blood_dylib)
    rust_path = _resolve_repo_path(args.rust_dylib)
    out_json = _resolve_repo_path(args.out)
    summary_json = _resolve_repo_path(args.summary_out)
    e2e_work_dir = REPO_ROOT / ".build" / "bench_e2e"

    report: Dict[str, Any] = {
        "schema_version": "duojing-bench/v1",
        "mode": "quick" if args.quick else "full",
        "only": args.only,
        "timestamp_utc": utc_timestamp_iso(),
        "git": collect_git_info(REPO_ROOT),
        "machine": collect_machine_info(),
        "compilers": collect_compiler_info(REPO_ROOT),
        "artifacts": {
            "blood": collect_artifact_info(blood_path),
            "rust": collect_artifact_info(rust_path),
        },
        "overall_pass": False,
        "fatal_error": None,
        "correctness": None,
        "engine_bench": None,
        "e2e_bench": None,
        "total_elapsed_s": 0.0,
    }

    need_dylibs = args.only in ("all", "correctness", "engine")
    blood_lib: Optional[EngineLib] = None
    rust_lib: Optional[EngineLib] = None

    if need_dylibs:
        try:
            blood_lib = EngineLib("blood", blood_path)
            rust_lib = EngineLib("rust", rust_path)
        except EngineLoadError as exc:
            report["fatal_error"] = str(exc)

    stage_results: List[bool] = []
    if report["fatal_error"] is None:
        if args.only in ("all", "correctness"):
            assert blood_lib is not None and rust_lib is not None
            corr_res = run_correctness_suite(blood_lib, rust_lib, quick=args.quick)
            report["correctness"] = corr_res
            stage_results.append(bool(corr_res.get("pass")))

        if args.only in ("all", "engine"):
            assert blood_lib is not None and rust_lib is not None
            eng_res = run_engine_benchmarks(
                blood_lib,
                rust_lib,
                quick=args.quick,
                rounds_override=args.rounds_engine,
                frames_override=args.frames_engine,
            )
            report["engine_bench"] = eng_res
            stage_results.append(bool(eng_res.get("pass")))

        if args.only in ("all", "e2e"):
            e2e_res = run_e2e_benchmark(
                repo_root=REPO_ROOT,
                work_dir=e2e_work_dir,
                quick=args.quick,
                rounds_override=args.rounds_e2e,
            )
            report["e2e_bench"] = e2e_res
            stage_results.append(bool(e2e_res.get("pass")))

        report["overall_pass"] = len(stage_results) > 0 and all(stage_results)

    report["total_elapsed_s"] = round(time.perf_counter() - t_start, 4)

    _atomic_write_json(out_json, report, compact=False)
    compact_summary = _build_compact_summary(report)
    _atomic_write_json(summary_json, compact_summary, compact=True)
    _print_compact_lines(report, out_json, summary_json)

    return 0 if report["overall_pass"] else 1


if __name__ == "__main__":
    sys.exit(main())
