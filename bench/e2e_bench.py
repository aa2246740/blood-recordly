"""真端到端导出基准：计时 scripts/studio.py export，并在计时外校验解码视频哈希、时长、帧数与音轨。"""

from __future__ import annotations

import csv
import gc
import hashlib
import json
import math
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from bench.stats import summarize_paired_rounds, summarize_series


def _run_cmd(
    cmd: List[str],
    cwd: Path,
    timeout: float = 180.0,
) -> subprocess.CompletedProcess:
    return subprocess.run(
        cmd,
        cwd=str(cwd),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=timeout,
        check=False,
    )


def _generate_synthetic_mp4(
    ffmpeg_bin: str,
    out_mp4: Path,
    w: int,
    h: int,
    fps: int,
    duration_s: float,
    cwd: Path,
) -> Tuple[bool, str]:
    """用 ffmpeg lavfi (testsrc2 + sine) 生成无外部依赖的含音轨合成 MP4。"""
    v_filter = f"testsrc2=size={w}x{h}:rate={fps}:duration={duration_s}"
    a_filter = f"sine=frequency=440:sample_rate=48000:duration={duration_s}"
    encoders = [
        ["-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p"],
        ["-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p"],
        ["-c:v", "mpeg4", "-q:v", "3", "-pix_fmt", "yuv420p"],
    ]
    last_err = ""
    for enc_args in encoders:
        cmd = [
            ffmpeg_bin,
            "-y",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            v_filter,
            "-f",
            "lavfi",
            "-i",
            a_filter,
            *enc_args,
            "-c:a",
            "aac",
            "-b:a",
            "128k",
            "-ac",
            "2",
            "-shortest",
            str(out_mp4),
        ]
        proc = _run_cmd(cmd, cwd=cwd, timeout=60.0)
        if proc.returncode == 0 and out_mp4.is_file() and out_mp4.stat().st_size > 0:
            return (True, enc_args[1])
        last_err = (proc.stderr or proc.stdout or f"exit={proc.returncode}").strip()
    return (False, f"合成输入视频失败: {last_err}")


def _write_trace_csv(trace_path: Path, duration_s: float, fps: int) -> None:
    """按 scripts/README.md 中的工程格式生成确定性 trace.csv（time_ms,x,y,click）。"""
    total_ms = int(round(duration_s * 1000))
    step_ms = max(1, int(round(1000.0 / fps)))
    n_rows = max(2, total_ms // step_ms + 1)
    click_rows = {
        max(1, n_rows // 8),
        max(2, (n_rows * 55) // 100),
    }
    with trace_path.open("w", encoding="utf-8", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["time_ms", "x", "y", "click"])
        for i in range(n_rows):
            t_ms = min(total_ms, i * step_ms)
            u = i / max(1, n_rows - 1)
            nx = round(0.15 + 0.70 * (0.5 + 0.5 * math.sin(2.0 * math.pi * u * 1.2 + 0.2)), 6)
            ny = round(0.15 + 0.70 * (0.5 + 0.5 * math.cos(2.0 * math.pi * u * 1.6 + 0.6)), 6)
            click = 1 if i in click_rows else 0
            writer.writerow([t_ms, f"{nx:.6f}", f"{ny:.6f}", click])


def _write_project_json(
    project_path: Path,
    input_name: str,
    trace_name: str,
    fps: int,
    duration_s: float,
    padding_px: int,
    radius_px: int,
) -> Dict[str, Any]:
    """按 scripts/README.md 中的工程格式写入项目配置（包含自动缩放、手动缩放段、留白圆角、渐变与音频）。"""
    manual_start = round(duration_s * 0.72, 3)
    manual_end = round(duration_s * 0.90, 3)
    cfg: Dict[str, Any] = {
        "input": input_name,
        "trace": trace_name,
        "start": 0.0,
        "end": 0.0,
        "speed": 1.0,
        "fps": fps,
        "width": 0,
        "zoom": 175,
        "padding": padding_px,
        "radius": radius_px,
        "top": "#4657BA",
        "bottom": "#181531",
        "smoothing": 65,
        "cursor": True,
        "autoZoom": True,
        "audio": True,
        "manual": [
            {"start": manual_start, "end": manual_end, "x": 0.3, "y": 0.7},
        ],
        "captions": [],
    }
    project_path.write_text(json.dumps(cfg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return cfg


def _ffprobe_media(ffprobe_bin: str, media_path: Path, cwd: Path) -> Tuple[Optional[Dict[str, Any]], Optional[str]]:
    cmd = [
        ffprobe_bin,
        "-v",
        "error",
        "-print_format",
        "json",
        "-show_format",
        "-show_streams",
        str(media_path),
    ]
    proc = _run_cmd(cmd, cwd=cwd, timeout=30.0)
    if proc.returncode != 0:
        return (None, f"ffprobe 失败 ({media_path.name}): {proc.stderr.strip()}")
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        return (None, f"ffprobe JSON 解析失败: {exc}")

    streams = data.get("streams", [])
    fmt = data.get("format", {})
    video = next((s for s in streams if s.get("codec_type") == "video"), None)
    audio = next((s for s in streams if s.get("codec_type") == "audio"), None)

    def _to_float(v: Any) -> Optional[float]:
        try:
            return float(v)
        except (TypeError, ValueError):
            return None

    def _to_int(v: Any) -> Optional[int]:
        try:
            return int(v)
        except (TypeError, ValueError):
            return None

    info = {
        "file_size_bytes": media_path.stat().st_size if media_path.is_file() else 0,
        "format_duration_s": _to_float(fmt.get("duration")),
        "video": (
            {
                "codec_name": video.get("codec_name"),
                "width": _to_int(video.get("width")),
                "height": _to_int(video.get("height")),
                "duration_s": _to_float(video.get("duration")) or _to_float(fmt.get("duration")),
                "nb_frames": _to_int(video.get("nb_frames")),
                "avg_frame_rate": video.get("avg_frame_rate"),
            }
            if video
            else None
        ),
        "audio": (
            {
                "codec_name": audio.get("codec_name"),
                "sample_rate": _to_int(audio.get("sample_rate")),
                "channels": _to_int(audio.get("channels")),
                "duration_s": _to_float(audio.get("duration")) or _to_float(fmt.get("duration")),
            }
            if audio
            else None
        ),
    }
    return (info, None)


def _decode_video_hashes(
    ffmpeg_bin: str,
    media_path: Path,
    w: int,
    h: int,
    cwd: Path,
) -> Tuple[Optional[Dict[str, Any]], Optional[str]]:
    """流式解码视频帧为原始 RGBA，统计精确帧数、全片哈希与逐帧哈希。"""
    frame_bytes = w * h * 4
    cmd = [
        ffmpeg_bin,
        "-v",
        "error",
        "-i",
        str(media_path),
        "-map",
        "0:v:0",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgba",
        "-",
    ]
    proc = subprocess.Popen(
        cmd,
        cwd=str(cwd),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    assert proc.stdout is not None
    assert proc.stderr is not None

    whole_hash = hashlib.sha256()
    frame_hashes: List[str] = []
    total_bytes = 0
    buf = bytearray()

    try:
        while True:
            chunk = proc.stdout.read(1024 * 1024)
            if not chunk:
                break
            total_bytes += len(chunk)
            whole_hash.update(chunk)
            buf.extend(chunk)
            while len(buf) >= frame_bytes:
                frame_hashes.append(hashlib.sha256(memoryview(buf)[:frame_bytes]).hexdigest())
                del buf[:frame_bytes]
        stderr_out = proc.stderr.read().decode("utf-8", errors="replace").strip()
        rc = proc.wait(timeout=60.0)
    except Exception as exc:
        proc.kill()
        return (None, f"视频解码异常: {exc}")

    if rc != 0:
        return (None, f"视频解码失败 (exit={rc}): {stderr_out}")
    if len(buf) != 0:
        return (None, f"视频解码字节数非整帧倍数: total={total_bytes}, rem={len(buf)}, frame_bytes={frame_bytes}")
    return (
        {
            "decoded_frame_count": len(frame_hashes),
            "decoded_bytes": total_bytes,
            "decoded_video_sha256": whole_hash.hexdigest(),
            "frame_hashes": frame_hashes,
        },
        None,
    )


def _decode_audio_hash(
    ffmpeg_bin: str,
    media_path: Path,
    cwd: Path,
) -> Tuple[Optional[Dict[str, Any]], Optional[str]]:
    """解码音轨为 PCM s16le，验证音轨真实可解、非空并记录哈希。"""
    cmd = [
        ffmpeg_bin,
        "-v",
        "error",
        "-i",
        str(media_path),
        "-map",
        "0:a:0",
        "-f",
        "s16le",
        "-acodec",
        "pcm_s16le",
        "-",
    ]
    proc = subprocess.Popen(
        cmd,
        cwd=str(cwd),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    assert proc.stdout is not None
    assert proc.stderr is not None

    h_audio = hashlib.sha256()
    total_bytes = 0
    try:
        while True:
            chunk = proc.stdout.read(256 * 1024)
            if not chunk:
                break
            total_bytes += len(chunk)
            h_audio.update(chunk)
        stderr_out = proc.stderr.read().decode("utf-8", errors="replace").strip()
        rc = proc.wait(timeout=60.0)
    except Exception as exc:
        proc.kill()
        return (None, f"音频解码异常: {exc}")

    if rc != 0:
        return (None, f"音频解码失败 (exit={rc}): {stderr_out}")
    return (
        {
            "decoded_audio_bytes": total_bytes,
            "decoded_audio_sha256": h_audio.hexdigest(),
        },
        None,
    )


def _verify_output_pair(
    ffmpeg_bin: str,
    ffprobe_bin: str,
    blood_mp4: Path,
    rust_mp4: Path,
    expected_w: int,
    expected_h: int,
    expected_duration_s: float,
    expected_frames: int,
    cwd: Path,
) -> Tuple[bool, Dict[str, Any], Optional[str]]:
    """计时外：全面校验同一配对轮次中 Blood 与 Rust 的导出成品。"""
    probe_b, err = _ffprobe_media(ffprobe_bin, blood_mp4, cwd)
    if err or probe_b is None:
        return (False, {}, f"Blood {err}")
    probe_r, err = _ffprobe_media(ffprobe_bin, rust_mp4, cwd)
    if err or probe_r is None:
        return (False, {}, f"Rust {err}")

    vb = probe_b.get("video")
    vr = probe_r.get("video")
    ab = probe_b.get("audio")
    ar = probe_r.get("audio")

    if not vb or not vr:
        return (False, {"blood": probe_b, "rust": probe_r}, "输出 MP4 缺少视频流")
    if (vb["width"], vb["height"]) != (expected_w, expected_h) or (vr["width"], vr["height"]) != (expected_w, expected_h):
        return (
            False,
            {"blood": probe_b, "rust": probe_r},
            f"分辨率不符 expected=({expected_w},{expected_h}), blood=({vb['width']},{vb['height']}), rust=({vr['width']},{vr['height']})",
        )
    if not ab or not ar:
        return (False, {"blood": probe_b, "rust": probe_r}, "输出 MP4 缺少音轨（audio=true 必须保留音频流）")
    if ab["sample_rate"] != ar["sample_rate"] or ab["channels"] != ar["channels"]:
        return (
            False,
            {"blood": probe_b, "rust": probe_r},
            f"双引擎音频参数不一致 blood={ab}, rust={ar}",
        )

    dur_b = probe_b["format_duration_s"] or vb["duration_s"]
    dur_r = probe_r["format_duration_s"] or vr["duration_s"]
    if dur_b is None or dur_r is None:
        return (False, {"blood": probe_b, "rust": probe_r}, "无法读取导出视频时长")
    if abs(dur_b - expected_duration_s) > 0.35 or abs(dur_r - expected_duration_s) > 0.35:
        return (
            False,
            {"blood": probe_b, "rust": probe_r},
            f"导出时长偏离预期 expected={expected_duration_s}s, blood={dur_b}s, rust={dur_r}s",
        )
    if abs(dur_b - dur_r) > 0.05:
        return (
            False,
            {"blood": probe_b, "rust": probe_r},
            f"Blood 与 Rust 导出时长不一致 blood={dur_b}s, rust={dur_r}s",
        )

    vdec_b, err = _decode_video_hashes(ffmpeg_bin, blood_mp4, expected_w, expected_h, cwd)
    if err or vdec_b is None:
        return (False, {}, f"Blood {err}")
    vdec_r, err = _decode_video_hashes(ffmpeg_bin, rust_mp4, expected_w, expected_h, cwd)
    if err or vdec_r is None:
        return (False, {}, f"Rust {err}")

    if vdec_b["decoded_frame_count"] <= 0 or vdec_b["decoded_frame_count"] != vdec_r["decoded_frame_count"]:
        return (
            False,
            {},
            f"解码帧数不一致 blood={vdec_b['decoded_frame_count']}, rust={vdec_r['decoded_frame_count']}",
        )
    if abs(vdec_b["decoded_frame_count"] - expected_frames) > 2:
        return (
            False,
            {},
            f"解码帧数偏离预期 expected≈{expected_frames}, got={vdec_b['decoded_frame_count']}",
        )

    adec_b, err = _decode_audio_hash(ffmpeg_bin, blood_mp4, cwd)
    if err or adec_b is None:
        return (False, {}, f"Blood {err}")
    adec_r, err = _decode_audio_hash(ffmpeg_bin, rust_mp4, cwd)
    if err or adec_r is None:
        return (False, {}, f"Rust {err}")
    if adec_b["decoded_audio_bytes"] <= 0 or adec_r["decoded_audio_bytes"] <= 0:
        return (False, {}, "解码音频为空")
    sr = ab["sample_rate"] or 48000
    ch = ab["channels"] or 2
    min_pcm_bytes = int(expected_duration_s * sr * ch * 2 * 0.70)
    if adec_b["decoded_audio_bytes"] < min_pcm_bytes or adec_r["decoded_audio_bytes"] < min_pcm_bytes:
        return (
            False,
            {},
            f"解码音频字节过短（疑似截断）: min_expected={min_pcm_bytes}, blood={adec_b['decoded_audio_bytes']}, rust={adec_r['decoded_audio_bytes']}",
        )

    video_hash_match = vdec_b["decoded_video_sha256"] == vdec_r["decoded_video_sha256"]
    audio_hash_match = adec_b["decoded_audio_sha256"] == adec_r["decoded_audio_sha256"]
    first_diff_frame: Optional[int] = None
    if not video_hash_match:
        for i, (hb, hr) in enumerate(zip(vdec_b["frame_hashes"], vdec_r["frame_hashes"])):
            if hb != hr:
                first_diff_frame = i
                break

    summary = {
        "video_width": expected_w,
        "video_height": expected_h,
        "decoded_frame_count": vdec_b["decoded_frame_count"],
        "blood_duration_s": round(dur_b, 4),
        "rust_duration_s": round(dur_r, 4),
        "blood_file_bytes": probe_b["file_size_bytes"],
        "rust_file_bytes": probe_r["file_size_bytes"],
        "blood_decoded_video_sha256": vdec_b["decoded_video_sha256"],
        "rust_decoded_video_sha256": vdec_r["decoded_video_sha256"],
        "video_hash_match": video_hash_match,
        "first_diff_frame": first_diff_frame,
        "audio_present": True,
        "audio_codec": ab["codec_name"],
        "audio_sample_rate": ab["sample_rate"],
        "audio_channels": ab["channels"],
        "blood_decoded_audio_bytes": adec_b["decoded_audio_bytes"],
        "rust_decoded_audio_bytes": adec_r["decoded_audio_bytes"],
        "blood_decoded_audio_sha256": adec_b["decoded_audio_sha256"],
        "rust_decoded_audio_sha256": adec_r["decoded_audio_sha256"],
        "audio_hash_match": audio_hash_match,
    }

    if not video_hash_match:
        return (
            False,
            summary,
            (
                f"解码视频帧哈希不一致（首次差异帧={first_diff_frame}）: "
                f"blood={vdec_b['decoded_video_sha256'][:12]}, rust={vdec_r['decoded_video_sha256'][:12]}"
            ),
        )

    if not audio_hash_match:
        return (False, summary, "两份成片解码后的 PCM 音频不一致")

    return (True, summary, None)


def _time_studio_export(
    repo_root: Path,
    studio_script: Path,
    project_json: Path,
    out_mp4: Path,
    engine: str,
) -> Tuple[bool, float, str]:
    """仅计时一次真实的 scripts/studio.py export 子进程端到端执行。"""
    if out_mp4.exists():
        out_mp4.unlink()
    cmd = [
        sys.executable,
        str(studio_script),
        "export",
        str(project_json),
        str(out_mp4),
        "--engine",
        engine,
    ]
    gc.collect()
    t0 = time.perf_counter_ns()
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(repo_root),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=180.0,
            check=False,
        )
    except subprocess.TimeoutExpired:
        t1 = time.perf_counter_ns()
        return (False, (t1 - t0) / 1_000_000_000.0, f"studio.py export ({engine}) 超时 (>180s)")
    t1 = time.perf_counter_ns()
    elapsed_s = (t1 - t0) / 1_000_000_000.0
    if proc.returncode != 0:
        err_msg = (proc.stderr or proc.stdout or f"exit={proc.returncode}").strip()
        return (False, elapsed_s, f"studio.py export ({engine}) 退出码 {proc.returncode}: {err_msg[:400]}")
    if not out_mp4.is_file() or out_mp4.stat().st_size == 0:
        return (False, elapsed_s, f"studio.py export ({engine}) 未生成有效输出文件: {out_mp4}")
    return (True, elapsed_s, "")


def run_e2e_benchmark(
    repo_root: Path,
    work_dir: Path,
    quick: bool = False,
    rounds_override: Optional[int] = None,
) -> Dict[str, Any]:
    """执行真端到端导出基准（生成合成 MP4 + trace + project -> 预热 -> AB/BA 配对 -> 计时外验片）。"""
    t_total = time.perf_counter()
    if quick:
        w, h, fps, duration_s = 640, 360, 30, 1.0
        pad, rad = 16, 10
        rounds = 2 if rounds_override is None else rounds_override
        workload_label = "360p-1s"
    else:
        w, h, fps, duration_s = 1920, 1080, 30, 3.0
        pad, rad = 32, 20
        rounds = 6 if rounds_override is None else rounds_override
        workload_label = "1080p-3s"

    studio_script = repo_root / "scripts" / "studio.py"
    if not studio_script.is_file():
        return {
            "workload": workload_label,
            "pass": False,
            "error": f"缺少端到端入口脚本: {studio_script}",
        }

    ffmpeg_bin = shutil.which("ffmpeg")
    ffprobe_bin = shutil.which("ffprobe")
    if not ffmpeg_bin or not ffprobe_bin:
        return {
            "workload": workload_label,
            "pass": False,
            "error": f"PATH 中缺少 ffmpeg 或 ffprobe (ffmpeg={ffmpeg_bin}, ffprobe={ffprobe_bin})",
        }

    # 验证 ffmpeg/ffprobe 实际可执行（避免坏动态库静默误导）
    for tool_name, tool_bin in (("ffmpeg", ffmpeg_bin), ("ffprobe", ffprobe_bin)):
        chk = _run_cmd([tool_bin, "-version"], cwd=repo_root, timeout=10.0)
        if chk.returncode != 0:
            return {
                "workload": workload_label,
                "pass": False,
                "error": f"{tool_name} 无法运行 ({tool_bin}, exit={chk.returncode}): {(chk.stderr or chk.stdout).strip()[:300]}",
            }

    if work_dir.exists():
        shutil.rmtree(work_dir)
    work_dir.mkdir(parents=True, exist_ok=True)

    input_name = f"input_{w}x{h}_{int(round(duration_s))}s.mp4"
    trace_name = "trace.csv"
    input_mp4 = work_dir / input_name
    trace_csv = work_dir / trace_name
    project_json = work_dir / "project.json"

    ok_gen, gen_info = _generate_synthetic_mp4(ffmpeg_bin, input_mp4, w, h, fps, duration_s, cwd=repo_root)
    if not ok_gen:
        return {"workload": workload_label, "pass": False, "error": gen_info}

    _write_trace_csv(trace_csv, duration_s, fps)
    project_cfg = _write_project_json(project_json, input_name, trace_name, fps, duration_s, pad, rad)
    input_probe, probe_err = _ffprobe_media(ffprobe_bin, input_mp4, cwd=repo_root)
    if probe_err or input_probe is None:
        return {"workload": workload_label, "pass": False, "error": f"合成源视频探测失败: {probe_err}"}

    expected_frames = int(round(duration_s * fps))

    # 预热（各跑 1 次，不计入正式统计）
    wu_b = work_dir / "warmup_blood.mp4"
    wu_r = work_dir / "warmup_rust.mp4"
    for eng, out_p in (("blood", wu_b), ("rust", wu_r)):
        ok, _, err = _time_studio_export(repo_root, studio_script, project_json, out_p, eng)
        if not ok:
            return {"workload": workload_label, "pass": False, "error": f"预热失败: {err}"}
    wu_ok, wu_verify, wu_err = _verify_output_pair(
        ffmpeg_bin, ffprobe_bin, wu_b, wu_r, w, h, duration_s, expected_frames, cwd=repo_root
    )
    if not wu_ok:
        return {
            "workload": workload_label,
            "pass": False,
            "error": f"预热验片失败: {wu_err}",
            "verification": wu_verify,
        }
    wu_b.unlink(missing_ok=True)
    wu_r.unlink(missing_ok=True)

    # AB/BA 配对交替正式计时
    blood_s: List[float] = []
    rust_s: List[float] = []
    orders: List[str] = []
    round_verifications: List[Dict[str, Any]] = []
    reference_video_hash: Optional[str] = None

    for r_idx in range(rounds):
        order = "AB" if (r_idx % 2 == 0) else "BA"
        orders.append(order)
        out_b = work_dir / f"round_{r_idx}_blood.mp4"
        out_r = work_dir / f"round_{r_idx}_rust.mp4"

        t_b = 0.0
        t_r = 0.0
        seq_engines = (("blood", "rust") if order == "AB" else ("rust", "blood"))
        for eng in seq_engines:
            out_p = out_b if eng == "blood" else out_r
            ok, elapsed_s, err = _time_studio_export(repo_root, studio_script, project_json, out_p, eng)
            if not ok:
                return {"workload": workload_label, "pass": False, "error": f"round={r_idx} {err}"}
            if eng == "blood":
                t_b = elapsed_s
            else:
                t_r = elapsed_s

        # 计时外验片
        ok_v, v_summary, v_err = _verify_output_pair(
            ffmpeg_bin, ffprobe_bin, out_b, out_r, w, h, duration_s, expected_frames, cwd=repo_root
        )
        if not ok_v:
            return {
                "workload": workload_label,
                "pass": False,
                "error": f"round={r_idx} 验片失败: {v_err}",
                "verification": v_summary,
            }

        if reference_video_hash is None:
            reference_video_hash = v_summary["blood_decoded_video_sha256"]
        cross_round_stable = v_summary["blood_decoded_video_sha256"] == reference_video_hash
        v_summary["round"] = r_idx
        v_summary["order"] = order
        v_summary["matches_round0_video_hash"] = cross_round_stable
        round_verifications.append(v_summary)

        blood_s.append(t_b)
        rust_s.append(t_r)

        # 清理中间轮次 MP4，保留最后一轮成片供人工抽查
        if r_idx < rounds - 1:
            out_b.unlink(missing_ok=True)
            out_r.unlink(missing_ok=True)

    b_stats = summarize_series(blood_s)
    r_stats = summarize_series(rust_s)
    paired = summarize_paired_rounds(blood_s, rust_s, orders)
    last_v = round_verifications[-1]

    return {
        "workload": workload_label,
        "pass": True,
        "elapsed_s": round(time.perf_counter() - t_total, 4),
        "config": {
            "dims": [w, h],
            "fps": fps,
            "duration_s": duration_s,
            "paired_rounds": rounds,
            "warmup_runs_per_engine": 1,
            "input_encoder": gen_info,
            "project": project_cfg,
        },
        "input_probe": input_probe,
        "orders": orders,
        "blood": {
            "round_s_summary": b_stats,
            "raw_round_s": [round(x, 4) for x in blood_s],
        },
        "rust": {
            "round_s_summary": r_stats,
            "raw_round_s": [round(x, 4) for x in rust_s],
        },
        "comparison": paired,
        "verification": {
            "all_rounds_video_hash_exact_blood_vs_rust": all(v["video_hash_match"] for v in round_verifications),
            "all_rounds_deterministic_across_rounds": all(v["matches_round0_video_hash"] for v in round_verifications),
            "all_rounds_audio_present": all(v["audio_present"] for v in round_verifications),
            "all_rounds_audio_hash_match": all(v["audio_hash_match"] for v in round_verifications),
            "decoded_frame_count": last_v["decoded_frame_count"],
            "decoded_video_sha256": last_v["blood_decoded_video_sha256"],
            "decoded_audio_sha256": last_v["blood_decoded_audio_sha256"],
            "blood_duration_s": last_v["blood_duration_s"],
            "rust_duration_s": last_v["rust_duration_s"],
            "audio_codec": last_v["audio_codec"],
            "audio_sample_rate": last_v["audio_sample_rate"],
            "audio_channels": last_v["audio_channels"],
            "rounds": round_verifications,
        },
    }
