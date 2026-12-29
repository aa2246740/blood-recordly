"""在同一台 Mac 交替运行旧版/新版导出，或测量同一个 Vision 人物抠像任务。"""
import argparse
import hashlib
import json
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASE = "c6f23bfbe7b34886dd3bf5fb2d4a0724ee10e45a"
BUILD = ROOT / ".build"
STUDIO = ROOT / "scripts/studio.py"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run_export(script, project, output, engine, device=None):
    cmd = [sys.executable, str(script), "export", str(project), str(output), "--engine", engine]
    if device:
        cmd.extend(["--cutout", device])
    start = time.perf_counter()
    result = subprocess.run(cmd, cwd=ROOT, capture_output=True, timeout=240)
    elapsed = time.perf_counter() - start
    if result.returncode:
        raise RuntimeError(result.stderr.decode("utf-8", "replace"))
    return round(elapsed, 5)


def exercise(tmp, project, modes, engine, frames, rounds, exact=()):
    raw = {key: [] for key in modes}
    orders, hashes, sizes = [], {}, {}
    names = list(modes)
    for n in range(-1, rounds):
        # 预热一遍。两种实现交替先后，四种设备循环换位。
        i = max(0, n) % len(names)
        order = names[i:] + names[:i]
        if n >= 0:
            orders.append(order)
        for key in order:
            output = tmp / (key + ".mp4")
            script, device = modes[key]
            elapsed = run_export(script, project, output, engine, device)
            if n >= 0:
                raw[key].append(elapsed)
            meta = json.loads(subprocess.check_output([
                "ffprobe", "-v", "error", "-show_entries", "stream=codec_type,nb_frames,width,height",
                "-of", "json", str(output)]))["streams"]
            video = next(s for s in meta if s["codec_type"] == "video")
            shape = (video["width"], video["height"], int(video["nb_frames"]),
                     any(s["codec_type"] == "audio" for s in meta))
            expected = (1920, 1080, 90, True) if frames == 90 else (1280, 720, 240, False)
            if shape != expected:
                raise RuntimeError(f"画幅、帧数或音轨校验失败，实测 {shape}")
            if key in exact:
                sha = digest(output)
                if hashes and sha not in hashes.values():
                    raise RuntimeError("优化前后的输出字节不一致")
                hashes[key] = sha
            sizes[key] = output.stat().st_size
            print(engine, n, key, elapsed, file=sys.stderr, flush=True)
    return {"engine": engine, "frames": frames, "orders": orders, "raw_s": raw,
            "median_s": {k: statistics.median(v) for k, v in raw.items()},
            "last_bytes": sizes, "exact_sha256": hashes}


def mask_check(project):
    """用实际画中画解码器检查 240 帧。比较设备间的一致性，不把 CPU 当人工标注。"""
    sys.path.insert(0, str(ROOT / "scripts"))
    import studio
    job = studio.Job(str(project), "rust")
    w, h, _, _ = studio.pip_geometry(job.w, job.h, job.planner.padding, job.webcam.width, job.webcam.height)
    decoder = studio.FrameDecoder(studio.tool("ffmpeg"), job.webcam, w, h, job.clip, hold_last=True)
    masks, overlap, fractions = {}, [], []
    threshold = bytes(x // 128 for x in range(256))
    try:
        for device in ("cpu", "ane"):
            masks[device] = studio.PersonMask(device)
        for index in range(job.nframes()):
            pixels = decoder.frame_at(index)
            bits = []
            for mask in masks.values():
                copy = (studio.U32 * (w * h)).from_buffer_copy(pixels)
                mask.apply(copy, w, h)
                binary = bytes(copy)[3::4].translate(threshold)
                if 0 not in binary or 1 not in binary:
                    raise RuntimeError(f"第 {index} 帧缺少前景或背景")
                bits.append(int.from_bytes(binary, "little"))
            cpu, ane = bits
            overlap.append(bin(cpu & ane).count("1") / bin(cpu | ane).count("1"))
            fractions.append(bin(ane).count("1") / (w * h))
    finally:
        decoder.close()
        for mask in masks.values():
            mask.close()
    return {"frames": len(overlap), "width": w, "height": h, "alpha_threshold": 128,
            "iou_min": min(overlap), "iou_median": statistics.median(overlap),
            "ane_area_min": min(fractions), "ane_area_max": max(fractions)}


def cutout(tmp, webcam, masks):
    config = json.loads((ROOT / "examples/demo/project.json").read_text())
    for key in ("input", "trace"):
        config[key] = str(ROOT / "examples/demo" / config[key])
    config["webcam"] = str(webcam.resolve())
    project = tmp / "person.json"
    project.write_text(json.dumps(config))
    devices = {key: (STUDIO, key) for key in ("cpu", "ane", "gpu", "auto")}
    result = mask_check(project) if masks else exercise(tmp, project, devices, "rust", 240, 4)
    result["webcam_sha256"] = digest(webcam)
    result["helper_sha256"] = digest(BUILD / "person_mask.dylib")
    return result


def variant(tmp, name):
    # 在临时目录复用同一对引擎。硬件实验只改编码选项，不改实际发布的脚本。
    folder = tmp / name
    scripts = folder / "scripts"
    scripts.mkdir(parents=True)
    (folder / ".build").mkdir()
    for lib in ("blood.dylib", "rust.dylib"):
        (folder / ".build" / lib).symlink_to(BUILD / lib)
    for file in ("studio.py", "studio_project.py"):
        if name == "old":
            data = subprocess.check_output(["git", "show", f"{BASE}:scripts/{file}"], cwd=ROOT)
        else:
            data = (ROOT / "scripts" / file).read_bytes()
            if file == "studio.py":
                old = b'"libx264", "-preset", "veryfast", "-crf", "18"'
                if data.count(old) != 1:
                    raise RuntimeError("请核对 H.264 编码参数")
                data = data.replace(old, b'"h264_videotoolbox", "-allow_sw", "0", "-q:v", "65"')
        (scripts / file).write_bytes(data)
    return scripts / "studio.py"


def standard(tmp):
    modes = {"old": (variant(tmp, "old"), None), "new": (STUDIO, None)}
    report = {"baseline": BASE}
    for label, project, frames in [
        ("1080p", BUILD / "bench_e2e/project.json", 90),
        ("demo", ROOT / "examples/demo/project.json", 240),
    ]:
        for engine in ("blood", "rust"):
            report[f"{label}/{engine}"] = exercise(tmp, project, modes, engine, frames, 6, modes)
    codecs = {"x264": (STUDIO, None), "videotoolbox": (variant(tmp, "vt"), None)}
    report["codecs"] = exercise(tmp, BUILD / "bench_e2e/project.json", codecs, "rust", 90, 6)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--webcam", type=Path, help="使用本机已有的真人小窗视频，测四种设备")
    parser.add_argument("--masks", action="store_true", help="只比较 CPU 和 ANE 的逐帧遮罩")
    args = parser.parse_args()
    if args.masks and not args.webcam:
        parser.error("--masks 需要 --webcam")
    with tempfile.TemporaryDirectory(dir=BUILD) as directory:
        tmp = Path(directory)
        result = cutout(tmp, args.webcam, args.masks) if args.webcam else standard(tmp)
        result["studio_sha256"] = digest(STUDIO)
        print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
