#!/usr/bin/env python3
"""Self-contained cross-Mac benchmark for metal-rec native Metal/x264/balanced/VT vs legacy Rust.

Generates identical deterministic 1080p60 & 4K60 product-demo UI fixtures on any Apple Silicon Mac,
runs paired interleaved cold-process export benchmarks, validates every MP4 (codec, frame count,
BT.709, faststart, Y-plane static code RMSE), and outputs a JSON report + Markdown table.
"""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import re
import shutil
import statistics
import struct
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / ".build" / "native-bench"
FIXTURES = WORK / "fixtures"
OUT = WORK / "out"
EXPORTER = ROOT / ".build" / "duojing-export"

# 16 unobstructed frames matching the central code editor box (cursor is at toggle/build buttons).
RMSE_FRAMES = sorted(set(range(80, 103, 3)) | set(range(210, 234, 3)))
RMSE_CROP = (552, 234, 568, 432)  # x, y, w, h -> [234:666, 552:1120]


def run_cmd(cmd, *, cwd=ROOT, env=None, capture=True, timeout=300):
    return subprocess.run(
        [str(c) for c in cmd],
        cwd=str(cwd),
        env=env,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
        text=True,
        check=True,
        timeout=timeout,
    )


def bench_env():
    env = os.environ.copy()
    local_bin = ROOT / ".build" / "local-bin"
    parts = [str(local_bin)] if local_bin.is_dir() else []
    for p in ("/opt/homebrew/bin", "/usr/local/bin"):
        if os.path.isdir(p):
            parts.append(p)
    parts.append(env.get("PATH", ""))
    env["PATH"] = ":".join(p for p in parts if p)
    env["DUOJING_METAL_CACHE"] = str(ROOT / ".build" / "metal-cache")
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return env


def sysinfo(env):
    def out(cmd):
        try:
            return run_cmd(cmd, env=env).stdout.strip()
        except Exception:
            return ""

    hw = out(["system_profiler", "SPHardwareDataType"])
    disp = out(["system_profiler", "SPDisplaysDataType"])
    chip = out(["sysctl", "-n", "machdep.cpu.brand_string"])
    mem_bytes = int(out(["sysctl", "-n", "hw.memsize"]) or "0")
    ncpu = int(out(["sysctl", "-n", "hw.ncpu"]) or "0")
    perf_cores = out(["sysctl", "-n", "hw.perflevel0.logicalcpu"])
    eff_cores = out(["sysctl", "-n", "hw.perflevel1.logicalcpu"])
    os_ver = out(["sw_vers", "-productVersion"])
    os_build = out(["sw_vers", "-buildVersion"])
    git_sha = out(["git", "rev-parse", "HEAD"])
    model_name = ""
    model_id = ""
    chip_line = ""
    for line in hw.splitlines():
        s = line.strip()
        if s.startswith("Model Name:"):
            model_name = s.split(":", 1)[1].strip()
        elif s.startswith("Model Identifier:"):
            model_id = s.split(":", 1)[1].strip()
        elif s.startswith("Chip:"):
            chip_line = s.split(":", 1)[1].strip()
    displays = []
    for line in disp.splitlines():
        s = line.strip()
        if any(k in s for k in ("Display Type:", "Resolution:", "UI Looks like:", "Refresh Rate", "Main Display:")):
            displays.append(s)

    return {
        "hostname": platform.node(),
        "arch": platform.machine(),
        "model_name": model_name,
        "model_identifier": model_id,
        "chip": chip_line or chip,
        "brand_string": chip,
        "cores_total": ncpu,
        "cores_perf": int(perf_cores) if perf_cores.isdigit() else None,
        "cores_eff": int(eff_cores) if eff_cores.isdigit() else None,
        "ram_gb": round(mem_bytes / (1024 ** 3), 1) if mem_bytes else None,
        "macos_version": os_ver,
        "macos_build": os_build,
        "displays": displays,
        "git_sha": git_sha,
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }


def build_fixtures(env):
    FIXTURES.mkdir(parents=True, exist_ok=True)
    short_dir = FIXTURES / "short"
    steady_dir = FIXTURES / "steady"
    long_dir = FIXTURES / "long"
    k4_dir = FIXTURES / "4k"
    for d in (short_dir, steady_dir, long_dir, k4_dir):
        d.mkdir(parents=True, exist_ok=True)

    short_vid = short_dir / "screen.mp4"
    short_trace = short_dir / "trace.csv"
    if not short_vid.exists() or not short_trace.exists():
        gen_bin = WORK / "generate_demo"
        if not gen_bin.exists():
            run_cmd(
                [
                    "swiftc",
                    "-O",
                    ROOT / "tools" / "generate_demo.swift",
                    "-framework",
                    "AVFoundation",
                    "-framework",
                    "CoreGraphics",
                    "-framework",
                    "CoreMedia",
                    "-framework",
                    "CoreText",
                    "-framework",
                    "CoreVideo",
                    "-framework",
                    "ImageIO",
                    "-framework",
                    "UniformTypeIdentifiers",
                    "-o",
                    gen_bin,
                ],
                env=env,
            )
        run_cmd([gen_bin, "--preset", "1080p60", "--out-dir", short_dir], env=env)

    # Steady shares the exact 1080p60 video with autoZoom disabled.
    steady_vid = steady_dir / "screen.mp4"
    if not steady_vid.exists():
        shutil.copy2(short_vid, steady_vid)
    shutil.copy2(short_trace, steady_dir / "trace.csv")

    # Long (24s, 1440 frames, 6 clicks) = 3x stream-copy concat of short + shifted trace.
    long_vid = long_dir / "screen.mp4"
    long_trace = long_dir / "trace.csv"
    if not long_vid.exists() or not long_trace.exists():
        concat_txt = long_dir / "concat.txt"
        concat_txt.write_text(
            f"file '{short_vid}'\nfile '{short_vid}'\nfile '{short_vid}'\n",
            encoding="utf-8",
        )
        run_cmd(
            [
                "ffmpeg",
                "-y",
                "-v",
                "error",
                "-f",
                "concat",
                "-safe",
                "0",
                "-i",
                concat_txt,
                "-c",
                "copy",
                long_vid,
            ],
            env=env,
        )
        rows = short_trace.read_text(encoding="utf-8").strip().splitlines()
        header, body = rows[0], rows[1:]
        merged = [header]
        for rep in range(3):
            offset = rep * 8000
            for line in body:
                t_ms, x, y, clk = line.split(",")
                merged.append(f"{int(t_ms) + offset},{x},{y},{clk}")
        long_trace.write_text("\n".join(merged) + "\n", encoding="utf-8")

    # 4K60 (8s, 480 frames, 2 clicks) = Lanczos upscale of short encoded to real 3840x2160 H.264.
    k4_vid = k4_dir / "screen.mp4"
    if not k4_vid.exists():
        run_cmd(
            [
                "ffmpeg",
                "-y",
                "-v",
                "error",
                "-i",
                short_vid,
                "-vf",
                "scale=3840:2160:flags=lanczos",
                "-c:v",
                "libx264",
                "-preset",
                "veryfast",
                "-crf",
                "16",
                "-pix_fmt",
                "yuv420p",
                "-r",
                "60",
                k4_vid,
            ],
            env=env,
        )
    shutil.copy2(short_trace, k4_dir / "trace.csv")

    projects = {
        "steady": (
            steady_dir / "project.json",
            {
                "input": "screen.mp4",
                "trace": "trace.csv",
                "start": 0.0,
                "end": 0.0,
                "speed": 1.0,
                "fps": 60,
                "width": 1920,
                "zoom": 175,
                "padding": 0,
                "radius": 0,
                "smoothing": 65,
                "cursor": True,
                "autoZoom": False,
                "audio": False,
                "manual": [],
                "captions": [],
            },
        ),
        "short": (
            short_dir / "project.json",
            {
                "input": "screen.mp4",
                "trace": "trace.csv",
                "start": 0.0,
                "end": 0.0,
                "speed": 1.0,
                "fps": 60,
                "width": 1920,
                "zoom": 175,
                "padding": 0,
                "radius": 0,
                "smoothing": 65,
                "cursor": True,
                "autoZoom": True,
                "audio": False,
                "manual": [],
                "captions": [],
            },
        ),
        "long": (
            long_dir / "project.json",
            {
                "input": "screen.mp4",
                "trace": "trace.csv",
                "start": 0.0,
                "end": 0.0,
                "speed": 1.0,
                "fps": 60,
                "width": 1920,
                "zoom": 175,
                "padding": 0,
                "radius": 0,
                "smoothing": 65,
                "cursor": True,
                "autoZoom": True,
                "audio": False,
                "manual": [],
                "captions": [],
            },
        ),
        "4k": (
            k4_dir / "project.json",
            {
                "input": "screen.mp4",
                "trace": "trace.csv",
                "start": 0.0,
                "end": 0.0,
                "speed": 1.0,
                "fps": 60,
                "width": 3840,
                "zoom": 175,
                "padding": 0,
                "radius": 0,
                "smoothing": 65,
                "cursor": True,
                "autoZoom": True,
                "audio": False,
                "manual": [],
                "captions": [],
            },
        ),
    }
    for path, cfg in projects.values():
        path.write_text(json.dumps(cfg), encoding="utf-8")
    return {k: v[0] for k, v in projects.items()}


def check_faststart(path: Path):
    data = path.read_bytes()
    pos = 0
    atoms = []
    while pos + 8 <= len(data):
        sz, typ = struct.unpack(">I4s", data[pos : pos + 8])
        if sz == 1:
            sz = struct.unpack(">Q", data[pos + 8 : pos + 16])[0]
        if sz == 0:
            break
        atoms.append(typ.decode("latin1"))
        pos += sz
    return "moov" in atoms and "mdat" in atoms and atoms.index("moov") < atoms.index("mdat")


def probe_video(path: Path, expected_w, expected_h, expected_frames, expect_bt709, env):
    fields = "width,height,codec_name,codec_tag_string,pix_fmt,nb_frames,duration,color_space,color_primaries,color_transfer,r_frame_rate"
    res = run_cmd(
        ["ffprobe", "-v", "error", "-show_entries", f"stream={fields}", "-of", "json", path],
        env=env,
    )
    streams = json.loads(res.stdout)["streams"]
    assert len(streams) == 1, f"expected 1 stream, got {len(streams)}"
    v = streams[0]
    assert v["codec_name"] == "h264"
    assert (int(v["width"]), int(v["height"])) == (expected_w, expected_h)
    assert int(v["nb_frames"]) == expected_frames, f"expected {expected_frames}, got {v['nb_frames']}"
    assert abs(float(v["duration"]) - expected_frames / 60.0) < 0.01
    assert v["r_frame_rate"] == "60/1"
    if expect_bt709:
        assert v["codec_tag_string"] == "avc1"
        assert v["pix_fmt"] == "yuv420p"
        assert all(v.get(k) == "bt709" for k in ("color_space", "color_primaries", "color_transfer"))
    return v


def extract_y_crops(path: Path, env):
    x, y, w, h = RMSE_CROP
    vf = (
        f"select='between(n,80,101)*not(mod(n-80,3))+between(n,210,231)*not(mod(n-210,3))',"
        f"crop={w}:{h}:{x}:{y},extractplanes=y"
    )
    proc = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", str(path), "-vf", vf, "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1"],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=True,
    )
    raw = proc.stdout
    expected = len(RMSE_FRAMES) * w * h
    assert len(raw) == expected, f"RMSE raw size {len(raw)} != {expected}"
    return raw


def compute_rmse(ref_bytes: bytes, test_bytes: bytes) -> float:
    acc = 0
    for a, b in zip(ref_bytes, test_bytes):
        d = a - b
        acc += d * d
    return math.sqrt(acc / len(ref_bytes))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--rounds-1080p", type=int, default=5)
    parser.add_argument("--rounds-4k", type=int, default=3)
    parser.add_argument("--skip-rust", action="store_true")
    parser.add_argument("--out", default=str(WORK / "results.json"))
    args = parser.parse_args()

    env = bench_env()
    if not EXPORTER.exists():
        raise SystemExit(f"Missing {EXPORTER}; run `make app` first.")

    OUT.mkdir(parents=True, exist_ok=True)
    info = sysinfo(env)
    projects = build_fixtures(env)

    # Warm up Metal binary archive before timed runs.
    warm = run_cmd([EXPORTER, "warmup"], env=env)
    print(f"[info] {info['model_name']} | {info['chip']} | {info['cores_total']}c | {info['ram_gb']} GB | macOS {info['macos_version']}", flush=True)
    print(f"[warmup] {warm.stdout.strip()}", flush=True)

    # Probe available native backends (check if x264 is linked in).
    probe_out = OUT / "probe_x264.mp4"
    probe_res = run_cmd([EXPORTER, "export", projects["steady"], probe_out, "--encoder", "x264"], env=env)
    has_x264 = "编码器 x264" in (probe_res.stdout + probe_res.stderr)
    info["x264_linked"] = has_x264
    print(f"[info] x264_linked={has_x264}", flush=True)

    engines = ["x264", "balanced", "vt"] if has_x264 else ["vt"]
    if not args.skip_rust:
        engines.append("rust")

    # Warm up legacy Rust path once if enabled.
    if "rust" in engines:
        run_cmd(
            [sys.executable, ROOT / "scripts" / "studio.py", "export", projects["steady"], OUT / "probe_rust.mp4", "--engine", "rust"],
            env=env,
        )

    ref_y = extract_y_crops(FIXTURES / "short" / "screen.mp4", env)

    raw_rows = []
    specs = {
        "steady": (1920, 1080, 480, args.rounds_1080p),
        "short": (1920, 1080, 480, args.rounds_1080p),
        "long": (1920, 1080, 1440, args.rounds_1080p),
        "4k": (3840, 2160, 480, args.rounds_4k),
    }

    # Build interleaved schedule.
    schedule = []
    for tag, (_, _, _, rounds) in specs.items():
        for trial in range(rounds):
            shift = trial % len(engines)
            order = engines[shift:] + engines[:shift]
            for eng in order:
                schedule.append((tag, eng, trial))

    rmse_cache = {}
    verified_decode = set()
    for idx, (tag, eng, trial) in enumerate(schedule, 1):
        w, h, nframes, _ = specs[tag]
        target = OUT / f"{tag}-{trial}-{eng}.mp4"
        if target.exists():
            target.unlink()
        if eng == "rust":
            cmd = [sys.executable, ROOT / "scripts" / "studio.py", "export", projects[tag], target, "--engine", "rust"]
        else:
            cmd = [EXPORTER, "export", projects[tag], target, "--encoder", eng]

        t0 = time.perf_counter()
        res = run_cmd(cmd, env=env)
        elapsed = time.perf_counter() - t0
        combined = res.stdout + "\n" + res.stderr

        video = probe_video(target, w, h, nframes, expect_bt709=(eng != "rust"), env=env)
        faststart = check_faststart(target)
        if eng in ("balanced", "vt"):
            assert faststart, f"{tag}/{eng} expected faststart"

        # Full decode check once per (tag, eng)
        if (tag, eng) not in verified_decode:
            run_cmd(["ffmpeg", "-v", "error", "-i", target, "-f", "null", "-"], env=env)
            verified_decode.add((tag, eng))

        stages = None
        for line in combined.splitlines():
            if line.strip().startswith("{"):
                try:
                    stages = json.loads(line.strip())
                    break
                except Exception:
                    pass

        rmse = None
        if tag == "steady":
            if eng not in rmse_cache:
                rmse_cache[eng] = compute_rmse(ref_y, extract_y_crops(target, env))
            rmse = rmse_cache[eng]

        size_bytes = target.stat().st_size
        row = {
            "tag": tag,
            "engine": eng,
            "trial": trial,
            "seconds": round(elapsed, 4),
            "fps": round(nframes / elapsed, 2),
            "mb": round(size_bytes / 1e6, 2),
            "bytes": size_bytes,
            "faststart": faststart,
            "rmse": round(rmse, 4) if rmse is not None else None,
            "stages": stages,
        }
        raw_rows.append(row)
        print(
            f"[{idx:02d}/{len(schedule)}] {tag:6s} {eng:8s} t={trial} -> {elapsed:.3f}s ({row['fps']:6.1f} fps, {row['mb']:5.2f} MB)"
            + (f" rmse={rmse:.3f}" if rmse is not None else ""),
            flush=True,
        )

    summary = {}
    for tag in specs:
        summary[tag] = {}
        for eng in engines:
            subset = [r for r in raw_rows if r["tag"] == tag and r["engine"] == eng]
            secs = [r["seconds"] for r in subset]
            fpss = [r["fps"] for r in subset]
            mbs = [r["mb"] for r in subset]
            entry = {
                "rounds": len(subset),
                "median_s": round(statistics.median(secs), 3),
                "min_s": round(min(secs), 3),
                "max_s": round(max(secs), 3),
                "median_fps": round(statistics.median(fpss), 1),
                "mb": round(statistics.median(mbs), 2),
                "faststart": subset[0]["faststart"],
            }
            if tag == "steady" and eng in rmse_cache:
                entry["rmse"] = round(rmse_cache[eng], 3)
            summary[tag][eng] = entry

    report = {
        "system": info,
        "summary": summary,
        "runs": raw_rows,
    }
    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")

    print("\n=== SUMMARY MARKDOWN ===")
    print(f"Machine: {info['model_name']} ({info['chip']}, {info['cores_total']}c, {info['ram_gb']} GB, macOS {info['macos_version']})")
    print("| 场景 | " + " | ".join(engines) + " |")
    print("| --- | " + " | ".join("---:" for _ in engines) + " |")
    for tag in ("steady", "short", "long", "4k"):
        cells = []
        for eng in engines:
            e = summary[tag][eng]
            cells.append(f"{e['median_s']:.3f}s ({e['median_fps']:.1f} fps, {e['mb']:.2f} MB)")
        print(f"| {tag} | " + " | ".join(cells) + " |")
    print("| steady RMSE | " + " | ".join(f"{summary['steady'][e].get('rmse', '-')}" for e in engines) + " |")
    print(f"\nSaved: {out_path}")


if __name__ == "__main__":
    main()
