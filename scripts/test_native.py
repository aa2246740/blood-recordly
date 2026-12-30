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
            "-module-cache-path", BUILD / "mac-work/module-cache",
            ROOT / "mac/Sources/Core/L10n.swift", ROOT / "mac/Sources/Core/Project.swift",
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

    def test_wallpaper_formats_and_portrait_vt_export(self):
        # 灰度 PNG、半透明 PNG 与 EXIF 旋转 JPEG 均须按 sRGB RGBA 正确叠加，且竖屏 9:16 不超过硬编尺寸限制。
        gray_png = self.folder / "gray.png"
        alpha_png = self.folder / "alpha.png"
        exif_jpg = self.folder / "exif6.jpg"
        swift_gen = """
import AppKit
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let grayURL = URL(fileURLWithPath: args[1])
let alphaURL = URL(fileURLWithPath: args[2])
let exifURL = URL(fileURLWithPath: args[3])

// 1. 灰度 PNG（纯中灰 128）
let gSpace = CGColorSpaceCreateDeviceGray()
let gCtx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32, space: gSpace, bitmapInfo: 0)!
gCtx.setFillColor(gray: 0.5, alpha: 1.0)
gCtx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
let gDest = CGImageDestinationCreateWithURL(grayURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(gDest, gCtx.makeImage()!, nil)
CGImageDestinationFinalize(gDest)

// 2. 30% 透明白色 PNG
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let aCtx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
aCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.3)
aCtx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
let aDest = CGImageDestinationCreateWithURL(alphaURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(aDest, aCtx.makeImage()!, nil)
CGImageDestinationFinalize(aDest)

// 3. EXIF Orientation 6 的 JPEG
let jCtx = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 256, space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
jCtx.setFillColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1.0)
jCtx.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
let jDest = CGImageDestinationCreateWithURL(exifURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(jDest, jCtx.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
CGImageDestinationFinalize(jDest)
"""
        run("swift", "-e", swift_gen, gray_png, alpha_png, exif_jpg)

        # 验证灰度壁纸不会导出成红色（左上角背景像素 R≈G≈B）
        gray_proj = self.project("gray-wp", end=0.2, fps=30, padding=80, radius=0, shadow=0,
                                 wallpaper=str(gray_png), webcam=None, captions=[])
        gray_out = self.folder / "gray.png.out.png"
        run(EXPORTER, "preview", gray_proj, gray_out, "--time", "0.0")
        rgb = run("ffmpeg", "-v", "error", "-i", gray_out, "-vf", "crop=1:1:4:4",
                  "-f", "rawvideo", "-pix_fmt", "rgb24", "pipe:1")
        self.assertEqual(len(rgb), 3)
        self.assertLess(max(rgb) - min(rgb), 10, f"灰度背景偏色: {list(rgb)}")
        self.assertTrue(95 <= rgb[0] <= 165, f"灰度背景亮度异常: {list(rgb)}")

        # 验证半透明白色壁纸叠加在深色渐变上，不是纯白 (255,255,255)
        alpha_proj = self.project("alpha-wp", end=0.2, fps=30, padding=80, radius=0, shadow=0,
                                  top="#000000", bottom="#000000", wallpaper=str(alpha_png), webcam=None, captions=[])
        alpha_out = self.folder / "alpha.out.png"
        run(EXPORTER, "preview", alpha_proj, alpha_out, "--time", "0.0")
        argb = run("ffmpeg", "-v", "error", "-i", alpha_out, "-vf", "crop=1:1:4:4",
                   "-f", "rawvideo", "-pix_fmt", "rgb24", "pipe:1")
        self.assertTrue(50 <= argb[0] <= 120, f"半透明背景应混合渐变而非纯白: {list(argb)}")

        # 验证 EXIF-6 竖屏旋转 JPEG + 9:16 竖屏 VideoToolbox 导出成功
        exif_proj = self.project("exif-vt", end=0.5, fps=30, width=0, canvasAspect=9.0 / 16,
                                 padding=40, shadow=45, wallpaper=str(exif_jpg), webcam=None, captions=[])
        exif_mp4 = self.folder / "exif_portrait.mp4"
        run(EXPORTER, "export", exif_proj, exif_mp4, "--encoder", "vt")
        streams = probe(exif_mp4)
        video = next(s for s in streams if s["codec_type"] == "video")
        self.assertEqual((video["width"], video["height"]), (720, 1280))
        self.assertEqual(int(video["nb_frames"]), 15)


if __name__ == "__main__":
    unittest.main(verbosity=2)
