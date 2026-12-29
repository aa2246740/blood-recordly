#!/usr/bin/env python3
"""双镜导出管线测试：真实引擎、真实 ffmpeg/ffprobe，不跑完整基准。

在仓库根目录执行：python3 scripts/test_studio.py
需要 .build/blood.dylib、.build/rust.dylib，以及 PATH 上的 ffmpeg / ffprobe。
"""

from __future__ import annotations

import cmath
import hashlib
import json
import os
import shutil
import signal
import struct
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


class BlitTests(unittest.TestCase):
    def test_alpha_clipping_and_lengths(self) -> None:
        # 3×2 图层覆盖 4×3 画面。按源像素逐个计算参考值，独立检查边界和舍入。
        layer = [(254, 103, 7, a) for a in (0, 1, 127, 128, 254, 255)]
        src = (studio.U32 * 6).from_buffer_copy(b"".join(map(bytes, layer)))
        background = bytes(range(4 * 3 * 4))
        for name in studio.ENGINES:
            engine = studio.Engine(name)
            for x, y in ((1, 1), (-1, -1), (2, 2), (-3, 0), (4, 0), (0, -2), (0, 3)):
                with self.subTest(engine=name, x=x, y=y):
                    expected = bytearray(background)
                    for i, pixel in enumerate(layer):
                        dx, dy = x + i % 3, y + i // 3
                        a = pixel[3]
                        if not (0 <= dx < 4 and 0 <= dy < 3) or not a:
                            continue
                        j = (dy * 4 + dx) * 4
                        for c in range(3):
                            expected[j + c] = (pixel[c] * a + background[j + c] * (255 - a) + 127) // 255
                        expected[j + 3] = 255
                    dst = (studio.U32 * 12).from_buffer_copy(background)
                    engine.blit(dst, 4, 3, src, 3, 2, x, y)
                    self.assertEqual(bytes(dst), expected)
            for sw, dw in ((4, 4), (3, 5)):
                dst = (studio.U32 * 12).from_buffer_copy(background)
                with self.assertRaises(sp.StudioError):
                    engine.blit(dst, dw, 3, src, sw, 2, 0, 0)
                self.assertEqual(bytes(dst), background)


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
            # 顺序渲染经过一次点击，与只重放状态的跳转预览逐像素对照。
            for i in range(job.frame_index_at(2.0) + 1):
                direct = renderer.frame(i)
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
        job = studio.Job(str(project), "rust")
        renderer = studio.Renderer(job, studio.tool("ffmpeg"), str(self.dir / "r"))
        try:
            for i in range(job.frame_index_at(0.5) + 1):
                direct = renderer.frame(i)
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

    def test_vfr_trim_speed_webcam_and_end_preview(self) -> None:
        # 主画面前 5 秒只有一帧红色，之后为蓝色。3 fps 摄像头第 2 秒从黄变绿，第 4 秒结束。
        screen, cam = self.dir / "vfr.mp4", self.dir / "cam.mp4"
        for path, source in (
            (screen, "color=red:s=160x96:r=10:d=10,drawbox=color=blue:t=fill:enable='gte(t,5)',"
                     "select='eq(n,0)+gte(t,5)'"),
            (cam, "color=yellow:s=160x96:r=3:d=4,drawbox=color=lime:t=fill:enable='gte(t,2)'"),
        ):
            subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", source, "-fps_mode", "vfr",
                            "-c:v", "libx264", "-bf", "0", str(path)], check=True)
        project = write_project(self.dir, input=str(screen), webcam=str(cam), trace=None, padding=0,
                                radius=0, captions=[], manual=[], start=1, end=6, speed=2, fps=4)
        job = studio.Job(str(project), "blood")
        renderer = studio.Renderer(job, studio.tool("ffmpeg"), str(self.dir))
        try:
            for i in range(10):
                frame = renderer.frame(i)  # 源时间 1.0, 1.5, …, 5.5
                self.assertGreater(frame[0 if i < 8 else 2], 240, i)
                pip = (70 * job.w + 125) * 4
                self.assertGreater(frame[pip + 1], 240, i)
                self.assertEqual(frame[pip] > 240, i < 2, i)
        finally:
            renderer.close()
        self.assertEqual(job.frame_index_at(6), 9)
        preview = self.dir / "end.png"
        proc = run_cli(["preview", str(project), str(preview), "--engine", "rust", "--time", "6.0004"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(decode_rgba(preview), frame)

    def test_cancel_mp4_cleans_up(self) -> None:
        project = write_project(self.dir, speed=0.25, fps=60, audio=False, captions=[], webcam=None)
        out = self.dir / "cancel.mp4"
        out.write_bytes(b"existing")
        env = dict(os.environ, TMPDIR=str(self.dir))
        with subprocess.Popen([PY, str(HERE / "studio.py"), "export", str(project), str(out),
                               "--engine", "blood"], stderr=subprocess.PIPE, text=True, env=env) as proc:
            for line in proc.stderr:
                if "渲染 30/" in line:
                    break
            else:
                self.fail("未能开始导出")
            proc.send_signal(signal.SIGINT)
            self.assertEqual(proc.wait(timeout=5), 1)
            self.assertIn("已中断", proc.stderr.read())
        self.assertEqual(out.read_bytes(), b"existing")
        self.assertFalse(list(self.dir.glob("*.part.*")))
        self.assertFalse(list(self.dir.glob("studio-export-*")))

    def test_speed_trim_and_audio(self) -> None:
        project = write_project(self.dir, start=1.0, end=2.0, speed=2.0, fps=10,
                                audio=True, webcam=None, captions=[])
        # 演示片没有音轨：先造一条带两轨声音的短视频。
        src = self.dir / "with-audio.mp4"
        made = subprocess.run([
            "ffmpeg", "-y", "-v", "error",
            "-i", str(DEMO / "screen.mp4"),
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
            "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=48000",
            "-map", "0:v:0", "-map", "1:a:0", "-map", "2:a:0",
            "-c:v", "copy", "-c:a", "aac", "-t", "2.2", str(src)],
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
        # 取左声道 0.1..0.2 秒，两个音调都恰好覆盖整数周期。重复混第一轨会丢掉 660 Hz。
        samples = struct.unpack("<9600h", audio.stdout[4800 * 4:9600 * 4])[::2]
        for hz in (440, 660):
            step = -2j * cmath.pi * hz / 48000
            peak = 2 * abs(sum(v * cmath.exp(step * i) for i, v in enumerate(samples))) / len(samples)
            self.assertGreater(peak, 1000, f"混音缺少 {hz} Hz")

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
        bare_path = write_project(self.dir, end=0.5, fps=5, audio=False, webcam=None, captions=[])
        bare_path = bare_path.rename(self.dir / "bare.json")
        full_path = write_project(self.dir, end=0.5, fps=5, audio=False,
                                  captions=[{"start": 0.0, "end": 0.5, "text": "打开菜单"}])
        a = self.dir / "a.png"
        b = self.dir / "b.png"
        self.assertEqual(run_cli(["preview", str(bare_path), str(a), "--engine", "rust", "--time", "0.2"]).returncode, 0)
        self.assertEqual(run_cli(["preview", str(full_path), str(b), "--engine", "rust", "--time", "0.2"]).returncode, 0)
        pa, pb = decode_rgba(a), decode_rgba(b)
        self.assertNotEqual(hashlib.sha256(pa).digest(), hashlib.sha256(pb).digest())
        # 左上角渐变不被画中画和底部字幕盖住。
        self.assertEqual(pa[:16], pb[:16])

    def test_prefetched_captions_match_direct_render(self) -> None:
        project = write_project(self.dir, start=0.2, end=1.2, fps=8, audio=False,
                                width=480, webcam=None, captions=[
            {"start": 0.1, "end": 0.7, "text": "第一行"},
            {"start": 0.45, "end": 0.95, "text": "重叠的第二行"},
            {"start": 0.95, "end": 1.2, "text": "第一行"},
        ])
        job = studio.Job(str(project), "rust")
        ffmpeg = studio.tool("ffmpeg")
        renderer = studio.Renderer(job, ffmpeg, str(self.dir / "direct"))
        try:
            expected = [hashlib.sha256(renderer.frame(i)).digest() for i in range(job.nframes())]
        finally:
            renderer.close()
        actual = []
        studio.render_range(job, ffmpeg, str(self.dir / "prefetch"), 0, job.nframes(),
                            lambda frame: actual.append(hashlib.sha256(frame).digest()))
        self.assertEqual(actual, expected)

    def test_cutout_requires_webcam_and_keeps_output(self) -> None:
        project = write_project(self.dir, webcam=None)
        out = self.dir / "existing.mp4"
        out.write_bytes(b"saved")
        proc = run_cli(["export", str(project), str(out), "--engine", "rust", "--cutout", "ane"])
        self.assertEqual(proc.returncode, 1)
        self.assertIn("画中画", proc.stderr)
        self.assertEqual(out.read_bytes(), b"saved")

    @unittest.skipUnless((ROOT / ".build/person_mask.dylib").is_file(), "请先执行 make app")
    def test_cutout_preserves_transparency_and_rejects_invalid_size(self) -> None:
        mask = studio.PersonMask("auto")
        try:
            # 即使 Vision 误判前景，原素材中全透明的像素也必须保持全透明。
            pixels = (studio.U32 * (320 * 240))(*([0x00112233] * (320 * 240)))
            with self.assertRaises(sp.StudioError):
                mask.apply(pixels, 321, 240)
            mask.apply(pixels, 320, 240)
            self.assertFalse(mask.has_foreground)
            self.assertTrue(all(p == 0x00112233 for p in pixels))
        finally:
            mask.close()

    def test_time_outside_clip_fails(self) -> None:
        project = write_project(self.dir, start=1.0, end=2.0)
        proc = run_cli(["preview", str(project), str(self.dir / "x.png"), "--engine", "rust", "--time", "0.2"])
        self.assertEqual(proc.returncode, 1)
        self.assertIn("剪辑范围", proc.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
