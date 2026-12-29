#!/usr/bin/env python3
"""双镜导出管线测试：真实引擎、真实 ffmpeg/ffprobe，不跑完整基准。

在仓库根目录执行：python3 scripts/test_studio.py
需要 .build/blood.dylib、.build/rust.dylib，以及 PATH 上的 ffmpeg / ffprobe。
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))

import studio  # noqa: E402
import studio_project as sp  # noqa: E402

DEMO = ROOT / "examples" / "demo"
PY = sys.executable


def need_tools() -> None:
    if shutil.which("ffmpeg") is None or shutil.which("ffprobe") is None:
        raise unittest.SkipTest("PATH 中没有 ffmpeg 或 ffprobe")
    for name in ("blood", "rust"):
        if not (ROOT / ".build" / f"{name}.dylib").is_file():
            raise unittest.SkipTest(f"缺少 .build/{name}.dylib")
    if not (DEMO / "screen.mp4").is_file():
        raise unittest.SkipTest("缺少 examples/demo/screen.mp4")


def run_cli(args):
    return subprocess.run([PY, str(HERE / "studio.py"), *args], cwd=str(ROOT),
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False)


def decode_rgba(path: Path) -> bytes:
    proc = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", str(path), "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1"],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if proc.returncode != 0:
        raise AssertionError(proc.stderr.decode("utf-8", "replace"))
    return proc.stdout


def probe(path: Path) -> dict:
    proc = subprocess.run(
        ["ffprobe", "-v", "error", "-print_format", "json", "-show_format", "-show_streams", str(path)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if proc.returncode != 0:
        raise AssertionError(proc.stderr.decode("utf-8", "replace"))
    return json.loads(proc.stdout)


def write_project(dirpath: Path, **overrides) -> Path:
    base = json.loads((DEMO / "project.json").read_text(encoding="utf-8"))
    base["input"] = str(DEMO / "screen.mp4")
    base["trace"] = str(DEMO / "trace.csv")
    base["webcam"] = str(DEMO / "webcam.mov")
    base.update(overrides)
    path = dirpath / "project.json"
    path.write_text(json.dumps(base, ensure_ascii=False), encoding="utf-8")
    return path


class ProjectTests(unittest.TestCase):
    def test_demo_project_loads(self) -> None:
        project = sp.load_project(str(DEMO / "project.json"))
        self.assertTrue(project.input.endswith("screen.mp4"))
        self.assertEqual(project.zoom, 185)
        self.assertEqual(len(project.captions), 3)
        self.assertEqual(len(project.manual), 1)
        trace = sp.load_trace(project.trace)
        self.assertGreater(len(trace.times), 10)
        self.assertGreater(len(trace.click_times), 0)

    def test_missing_input_is_chinese_error(self) -> None:
        proc = run_cli(["export", str(ROOT / "no-such.json"), str(ROOT / "out.mp4"), "--engine", "rust"])
        self.assertEqual(proc.returncode, 1)
        self.assertIn("错误", proc.stderr)
        self.assertEqual(proc.stdout, "")


class RenderTests(unittest.TestCase):
    def setUp(self) -> None:
        need_tools()
        self.tmp = tempfile.TemporaryDirectory(prefix="studio-test-")
        self.dir = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_preview_is_engine_pixels(self) -> None:
        project = write_project(self.dir, end=2.2, fps=10, webcam=None, captions=[])
        out = self.dir / "frame.png"
        proc = run_cli(["preview", str(project), str(out), "--engine", "rust", "--time", "2.0"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        got = decode_rgba(out)
        ffmpeg = studio.tool("ffmpeg")
        job = studio.Job(str(project), "rust")
        renderer = studio.Renderer(job, ffmpeg, str(self.dir))
        try:
            direct = renderer.frame(job.frame_index_at(2.0))
        finally:
            renderer.close()
        self.assertEqual(hashlib.sha256(got).hexdigest(), hashlib.sha256(direct).hexdigest())

    def test_preview_matches_export_frame_and_both_engines(self) -> None:
        project = write_project(self.dir, end=1.0, fps=10, audio=False)
        png = self.dir / "p.png"
        mp4 = self.dir / "o.mp4"
        self.assertEqual(run_cli(["preview", str(project), str(png), "--engine", "blood", "--time", "0.5"]).returncode, 0)
        self.assertEqual(run_cli(["export", str(project), str(mp4), "--engine", "rust"]).returncode, 0)
        preview = decode_rgba(png)
        video = decode_rgba(mp4)
        frame_bytes = 1280 * 720 * 4
        self.assertEqual(len(video) % frame_bytes, 0)
        # 0.5s * 10fps = 第 5 帧。有损编码后不能比哈希，改比直接渲染。
        job = studio.Job(str(project), "blood")
        renderer = studio.Renderer(job, studio.tool("ffmpeg"), str(self.dir / "r"))
        try:
            direct = renderer.frame(job.frame_index_at(0.5))
        finally:
            renderer.close()
        self.assertEqual(preview, direct)
        info = probe(mp4)
        video_stream = next(s for s in info["streams"] if s["codec_type"] == "video")
        self.assertEqual((video_stream["width"], video_stream["height"]), (1280, 720))
        self.assertEqual(int(video_stream.get("nb_frames") or 0) or len(video) // frame_bytes, 10)
        self.assertFalse(any(s["codec_type"] == "audio" for s in info["streams"]))

    def test_engines_agree_and_repeat(self) -> None:
        project = write_project(self.dir, end=0.8, fps=8, audio=False, webcam=None, captions=[])
        hashes = []
        for engine in ("blood", "rust", "blood"):
            out = self.dir / f"{engine}-{len(hashes)}.mp4"
            proc = run_cli(["export", str(project), str(out), "--engine", engine])
            self.assertEqual(proc.returncode, 0, proc.stderr)
            hashes.append(hashlib.sha256(decode_rgba(out)).hexdigest())
        self.assertEqual(len(set(hashes)), 1)

    def test_speed_trim_and_audio(self) -> None:
        project = write_project(self.dir, start=1.0, end=2.0, speed=2.0, fps=10,
                                audio=True, webcam=None, captions=[])
        # 演示片没有音轨：先造一条带两轨声音的短视频。
        src = self.dir / "with-audio.mp4"
        made = subprocess.run([
            "ffmpeg", "-y", "-v", "error",
            "-i", str(DEMO / "screen.mp4"),
            "-f", "lavfi", "-t", "8", "-i", "sine=frequency=440:sample_rate=48000",
            "-f", "lavfi", "-t", "8", "-i", "sine=frequency=660:sample_rate=48000",
            "-map", "0:v:0", "-map", "1:a:0", "-map", "2:a:0",
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "23", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-shortest", str(src)],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        self.assertEqual(made.returncode, 0, made.stderr.decode("utf-8", "replace"))
        data = json.loads(project.read_text(encoding="utf-8"))
        data["input"] = str(src)
        project.write_text(json.dumps(data), encoding="utf-8")
        out = self.dir / "fast.mp4"
        proc = run_cli(["export", str(project), str(out), "--engine", "rust"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        info = probe(out)
        duration = float(info["format"]["duration"])
        self.assertAlmostEqual(duration, 0.5, delta=0.15)
        self.assertTrue(any(s["codec_type"] == "audio" for s in info["streams"]))
        audio = subprocess.run(
            ["ffmpeg", "-v", "error", "-i", str(out), "-map", "0:a:0", "-f", "s16le", "-acodec", "pcm_s16le", "pipe:1"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        self.assertEqual(audio.returncode, 0)
        self.assertGreater(len(audio.stdout), 48000)  # 约半秒立体声

    def test_gif_and_overwrite(self) -> None:
        project = write_project(self.dir, end=0.4, fps=5, audio=False, webcam=None, captions=[])
        out = self.dir / "clip.gif"
        out.write_bytes(b"stale")
        proc = run_cli(["export", str(project), str(out), "--engine", "blood"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertTrue(out.read_bytes().startswith(b"GIF"))
        info = probe(out)
        video = next(s for s in info["streams"] if s["codec_type"] == "video")
        self.assertEqual(video["codec_name"], "gif")
        self.assertEqual((video["width"], video["height"]), (1280, 720))

    def test_captions_and_webcam_change_pixels(self) -> None:
        bare = write_project(self.dir, end=0.5, fps=5, audio=False, webcam=None, captions=[])
        full = write_project(self.dir, end=0.5, fps=5, audio=False)
        # write_project 用同一个文件名，分开写。
        bare_path = self.dir / "bare.json"
        full_path = self.dir / "full.json"
        bare_path.write_text(Path(bare).read_text(encoding="utf-8"), encoding="utf-8")
        data = json.loads(Path(bare).read_text(encoding="utf-8"))
        data["webcam"] = str(DEMO / "webcam.mov")
        data["captions"] = [{"start": 0.0, "end": 0.5, "text": "打开菜单"}]
        full_path.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
        a = self.dir / "a.png"
        b = self.dir / "b.png"
        self.assertEqual(run_cli(["preview", str(bare_path), str(a), "--engine", "rust", "--time", "0.2"]).returncode, 0)
        self.assertEqual(run_cli(["preview", str(full_path), str(b), "--engine", "rust", "--time", "0.2"]).returncode, 0)
        pa, pb = decode_rgba(a), decode_rgba(b)
        self.assertNotEqual(hashlib.sha256(pa).digest(), hashlib.sha256(pb).digest())
        # 左上角渐变不被画中画和底部字幕盖住。
        self.assertEqual(pa[:16], pb[:16])

    def test_time_outside_clip_fails(self) -> None:
        project = write_project(self.dir, start=1.0, end=2.0)
        proc = run_cli(["preview", str(project), str(self.dir / "x.png"), "--engine", "rust", "--time", "0.2"])
        self.assertEqual(proc.returncode, 1)
        self.assertIn("剪辑范围", proc.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
