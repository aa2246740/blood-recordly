"""macOS 真机硬件导出回归测试，运行 make test-native。"""

import json
import os
import signal
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time
import unittest

from studio_project import StudioError, load_project, project_from_dict


ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / ".build"
EXPORTER = BUILD / "duojing-export"
STUDIO = ROOT / "scripts/studio.py"
DEMO = ROOT / "examples/demo"


def run(*args, **options):
    result = subprocess.run(args, cwd=ROOT, capture_output=True, timeout=90, **options)
    if result.returncode:
        raise AssertionError(result.stderr.decode(errors="replace"))
    return result.stdout


def probe(target):
    return json.loads(run("ffprobe", "-v", "error", "-show_streams", "-of", "json", target))["streams"]


class NativeExportTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        directory = tempfile.TemporaryDirectory(dir=BUILD)
        cls.addClassCleanup(directory.cleanup)
        cls.folder = Path(directory.name)
        source = cls.folder / "screen.mp4"
        run("ffmpeg", "-v", "error", "-i", DEMO / "screen.mp4", "-f", "lavfi", "-i",
            "sine=frequency=660:sample_rate=48000:duration=8", "-map", "0:v", "-map", "1:a",
            "-c:v", "copy", "-c:a", "aac", "-shortest", source)
        # The bridge is linked statically only when the build found libx264.
        cls.has_x264 = b"_DJOpenEncoder" in run("nm", "-gU", EXPORTER)
        cls.settings = json.loads((DEMO / "project.json").read_text())
        cls.settings.update(input=str(source), trace=str(DEMO / "trace.csv"),
                            webcam=str(DEMO / "webcam.mov"), audio=True)

    def project(self, name, **options):
        path = self.folder / f"{name}.json"
        path.write_text(json.dumps(dict(self.settings, **options)))
        return path

    def test_project_modes(self):
        self.assertEqual(load_project(str(self.project("default"))).camera_mode, "recordly")
        self.assertEqual(load_project(str(self.project("classic", cameraMode="classic"))).camera_mode,
                         "classic")
        with self.assertRaises(StudioError):
            project_from_dict({"input": "clip.mp4", "cameraMode": "unknown"}, "test.json")

    def test_both_cameras_with_audio_webcam_captions_and_manual_focus(self):
        project = self.project("tutorial", cameraMode="classic")
        tracks = {}
        for mode in ("recordly", "classic"):
            target = self.folder / f"{mode}.mp4"
            dump = target.with_suffix(".json")
            # Prevent accidental invocation of Python or FFmpeg by the native path.
            run(EXPORTER, "export", project, target, "--camera", mode, "--dump-camera", dump,
                env=dict(os.environ, PATH="/nonexistent"))
            frames = json.loads(dump.read_text())
            tracks[mode] = frames
            self.assertEqual(len(frames), 240)
            manual = frames[6 * self.settings["fps"]]
            self.assertAlmostEqual(manual["scale"], 1.85)
            self.assertAlmostEqual(manual["focus_y"], 0.79)
            self.assertEqual(manual["cursor_visible"], 0)
            streams = {stream["codec_type"]: stream for stream in probe(target)}
            video = streams["video"]
            self.assertEqual((video["codec_name"], video["width"], video["height"]),
                             ("h264", 1280, 720))
            self.assertEqual(int(video["nb_frames"]), len(frames))
            self.assertEqual(video["r_frame_rate"], "30/1")
            for field in ("color_space", "color_transfer", "color_primaries"):
                self.assertEqual(video[field], "bt709")
            audio = streams["audio"]
            self.assertEqual((audio["codec_name"], audio["sample_rate"], audio["channels"]),
                             ("aac", "48000", 2))
            self.assertAlmostEqual(float(audio["duration"]), 8, delta=0.05)
        self.assertFalse(list(self.folder.glob(".duojing-*")))
        self.assertNotEqual([frame["scale"] for frame in tracks["recordly"]],
                            [frame["scale"] for frame in tracks["classic"]])

    def test_trim_speed_and_audio_sync(self):
        for speed in (0.5, 1.5):
            project = self.project("timing", start=0.37, end=1.60, speed=speed, width=640, fps=24)
            target = self.folder / "timing.mp4"
            run(sys.executable, STUDIO, "export", project, target, "--engine", "metal",
                "--camera", "recordly")
            streams = {stream["codec_type"]: stream for stream in probe(target)}
            video = streams["video"]
            self.assertEqual((video["width"], video["height"]), (640, 360))
            self.assertEqual(int(video["nb_frames"]), 60 if speed == 0.5 else 20)
            # Allow sub-frame AAC packet quantization variance (<15 ms vs 21.3 ms AAC frame) across macOS 26/27.
            self.assertAlmostEqual(float(streams["audio"]["duration"]), 1.23 / speed, delta=0.015)

    def test_preview_layers_and_native_dispatch(self):
        target = self.folder / "preview.png"

        def preview(name, **options):
            project = self.project(name, **options)
            run(sys.executable, STUDIO, "preview", project, target, "--engine", "metal",
                "--time", "1.4", "--camera", "recordly")
            data = target.read_bytes()
            self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
            self.assertEqual(struct.unpack(">II", data[16:24]), (1280, 720))
            return run("ffmpeg", "-v", "error", "-i", target, "-f", "rawvideo",
                       "-pix_fmt", "rgb24", "pipe:1")

        composed = preview("full")
        no_text = preview("no-text", captions=[])
        blank_overlap = preview("blank-captions", captions=[
            {"start": 0.0, "end": 3.0, "text": ""},
            {"start": 0.5, "end": 3.0, "text": "   "},
        ])
        self.assertEqual(no_text, blank_overlap)
        self.assertNotEqual(composed, preview("no-camera", webcam=None))
        self.assertNotEqual(composed, no_text)
        self.assertNotEqual(composed, preview("square", radius=0))
        self.assertNotEqual(composed[:3], composed[-3:])

    def test_chunk_inputs_match_sequential_decode(self):
        # The cut falls between source frames and produces uneven partitions.
        project = self.project("seek", start=0.071, end=7.93, speed=0.9, fps=60, webcam=None)
        reader = self.folder / "chunk-reader"
        run("swiftc", "-parse-as-library", "-swift-version", "5", "-target", "arm64-apple-macos15.0",
            "-module-cache-path", BUILD / "mac-work/module-cache", ROOT / "mac/Sources/Core/Project.swift",
            ROOT / "mac/Tools/Export/Media.swift", ROOT / "mac/Tests/ChunkReader.swift", "-o", reader)
        checks = run(reader, project).decode()
        for count in (2, 3, 4):
            self.assertIn(f"{count} 段，524 帧", checks)

    def test_encoder_selection_and_multichunk_timing(self):
        project = self.project("chunks", start=0.07, end=7.97, fps=60, width=640, webcam=None)
        count = 474
        for mode in ("vt", "x264", "balanced", "auto"):
            with self.subTest(mode=mode):
                target = self.folder / f"chunks-{mode}.mp4"
                command = [sys.executable, STUDIO, "export", project, target, "--engine", "metal",
                           "--encoder", mode]
                result = subprocess.run(command, timeout=60, capture_output=True)
                if mode in ("x264", "balanced") and not self.has_x264:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("未包含 x264", result.stderr.decode())
                    continue
                self.assertEqual(result.returncode, 0, result.stderr.decode())
                parallel = self.has_x264 and mode != "vt"
                label = "x264-balanced" if mode == "balanced" else "x264"
                expected = f"编码器 {label}，共 2 段" if parallel else "编码器 vt，共 1 段"
                self.assertIn(expected, result.stderr.decode())
                streams = probe(target)
                self.assertEqual(len(streams), 2)
                video, = [stream for stream in streams if stream["codec_type"] == "video"]
                audio, = [stream for stream in streams if stream["codec_type"] == "audio"]
                self.assertEqual(video["codec_tag_string"], "avc1")
                self.assertEqual(int(video["nb_frames"]), count)
                for field in ("color_space", "color_transfer", "color_primaries"):
                    self.assertEqual(video[field], "bt709")
                self.assertEqual(audio["codec_name"], "aac")
                self.assertAlmostEqual(float(audio["duration"]), count / 60, delta=0.05)
                packets = json.loads(run("ffprobe", "-v", "error", "-select_streams", "v:0",
                                         "-show_entries", "packet=pts_time,dts_time,flags",
                                         "-of", "json", target))["packets"]
                self.assertEqual(len(packets), count)
                for index, packet in enumerate(packets):
                    for time_key in ("pts_time", "dts_time"):
                        self.assertAlmostEqual(float(packet[time_key]), index / 60, delta=1e-6)
                if parallel:
                    # The boundary at 237 is not a multiple of the 120-frame GOP.
                    self.assertIn("K", packets[count // 2]["flags"])
                    self.assertEqual(target.read_bytes().count(b"avcC"), 1)
                run("ffmpeg", "-v", "error", "-xerror", "-i", target, "-f", "null", "-")

    def test_cancellation_during_encoding_cleans_staging_directory(self):
        self.check_cancellation("vt", signal.SIGTERM)

    def test_multichunk_cancellation_preserves_file(self):
        if not self.has_x264:
            self.skipTest("本次构建没有 x264 静态库")
        for kind in (signal.SIGINT, signal.SIGTERM):
            with self.subTest(kind=kind):
                self.check_cancellation("x264", kind)

    def check_cancellation(self, mode, kind):
        project = self.project("cancel", speed=0.5, fps=60, webcam=None)
        target = self.folder / "cancel.mp4"
        target.write_bytes(b"original")
        command = [EXPORTER, "export", project, target, "--encoder", mode]
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            try:
                deadline = time.monotonic() + 15
                while not list(self.folder.glob(".duojing-*/render.mp4*")):
                    self.assertIsNone(process.poll(), "导出提前结束")
                    self.assertLess(time.monotonic(), deadline, "等待编码启动超时")
                    time.sleep(0.01)
                process.send_signal(kind)
                _, error = process.communicate(timeout=15)
                self.assertNotEqual(process.returncode, 0)
                self.assertIn("已取消导出", error.decode())
            finally:
                if process.poll() is None:
                    process.kill()
        self.assertEqual(target.read_bytes(), b"original")
        self.assertFalse(list(self.folder.glob(".duojing-*")))

    def test_failure_preserves_existing_destination(self):
        project = self.project("missing", webcam="不存在.mov")
        target = self.folder / "existing.mp4"
        target.write_bytes(b"original")
        result = subprocess.run([EXPORTER, "export", project, target], capture_output=True, timeout=30)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("处理失败", result.stderr.decode())
        self.assertEqual(target.read_bytes(), b"original")
        self.assertFalse(list(self.folder.glob(".duojing-*")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
