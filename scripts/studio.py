#!/usr/bin/env python3
"""双镜导出与预览。

像素只由 .build/blood.dylib 或 .build/rust.dylib 的 render_frame 产生。
本脚本负责解码、逐帧喂给引擎、混音、摄像头画中画、字幕烧录和编码。
Python 3.9+ 标准库；ffmpeg / ffprobe 从 PATH 查找。

MP4 只开一个编码进程，帧从内存直接写入它的标准输入，不落整段原始像素。
画中画和字幕在内存里叠到引擎帧上。GIF 需要两遍调色板，才把原始帧写到临时文件。
"""

from __future__ import annotations

import argparse
import ctypes
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
from typing import Dict, List, Optional, Sequence, Tuple

from studio_project import (
    MAX_TIME_MS,
    N_PARAMS,
    N_STATE,
    Caption,
    captions_at,
    load_project,
    load_trace,
    output_size,
    resolve_clip,
)

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENGINES = ("blood", "rust")
U32 = ctypes.c_uint32
U32Ptr = ctypes.POINTER(U32)

# 画中画约占成片宽度的 22%，贴在圆角内容区右下角。
PIP_WIDTH_NUM = 22
PIP_WIDTH_DEN = 100
PIP_MARGIN = 16


def eprint(*args: object) -> None:
    print(*args, file=sys.stderr)


def progress(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


# ---------------------------------------------------------------------------
# 引擎
# ---------------------------------------------------------------------------

class Engine:
    def __init__(self, name: str) -> None:
        if name not in ENGINES:
            raise StudioErrorName(name)
        self.name = name
        self.path = os.path.join(REPO_ROOT, ".build", f"{name}.dylib")
        if not os.path.isfile(self.path):
            raise StudioError(f"找不到引擎动态库 {self.path}，请先在仓库根目录执行 make engines")
        try:
            lib = ctypes.CDLL(self.path)
        except OSError as exc:
            raise StudioError(f"无法加载引擎 {self.path}：{exc}") from None
        try:
            fn = lib.render_frame
        except AttributeError:
            raise StudioError(f"引擎 {self.path} 没有导出 render_frame") from None
        fn.argtypes = [U32Ptr, ctypes.c_size_t, U32Ptr, ctypes.c_size_t,
                       U32Ptr, ctypes.c_size_t, U32Ptr, ctypes.c_size_t]
        fn.restype = ctypes.c_int32
        self._fn = fn

    def render(self, src, dst, params, state) -> int:
        return int(self._fn(src, len(src), dst, len(dst), params, N_PARAMS, state, N_STATE))


def StudioErrorName(name: str):
    from studio_project import StudioError as E
    return E(f"未知引擎 \"{name}\"，只能是 blood 或 rust")


from studio_project import StudioError  # noqa: E402


# ---------------------------------------------------------------------------
# ffmpeg
# ---------------------------------------------------------------------------

def tool(name: str) -> str:
    path = shutil.which(name)
    if not path:
        raise StudioError(f"PATH 中找不到 {name}，请先安装 FFmpeg 并保证 {name} 可执行")
    return path


def run(cmd: Sequence[str], timeout: float = 120.0) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(list(cmd), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              timeout=timeout, check=False)
    except subprocess.TimeoutExpired:
        raise StudioError(f"命令超时：{os.path.basename(cmd[0])}") from None
    except OSError as exc:
        raise StudioError(f"无法执行 {cmd[0]}：{exc.strerror or exc}") from None


def ffprobe_json(path: str) -> dict:
    proc = run([tool("ffprobe"), "-v", "error", "-print_format", "json",
                "-show_format", "-show_streams", path])
    if proc.returncode != 0:
        detail = proc.stderr.decode("utf-8", "replace").strip()
        raise StudioError(f"无法读取媒体文件 {path}" + (f"：{detail}" if detail else ""))
    try:
        return json.loads(proc.stdout.decode("utf-8"))
    except json.JSONDecodeError:
        raise StudioError(f"ffprobe 返回的不是 JSON：{path}") from None


def _f(value, default: float = 0.0) -> float:
    try:
        return float(value)
    except (TypeError, ValueError):
        return default


def _i(value, default: int = 0) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def _rate(text) -> float:
    if not text or text == "0/0":
        return 0.0
    if isinstance(text, str) and "/" in text:
        a, b = text.split("/", 1)
        den = _f(b)
        return _f(a) / den if den else 0.0
    return _f(text)


class VideoInfo:
    def __init__(self, path: str) -> None:
        info = ffprobe_json(path)
        video = next((s for s in info.get("streams", []) if s.get("codec_type") == "video"), None)
        if video is None:
            raise StudioError(f"媒体文件没有视频轨：{path}")
        self.path = path
        self.width = _i(video.get("width"))
        self.height = _i(video.get("height"))
        if self.width < 2 or self.height < 2:
            raise StudioError(f"视频尺寸无效：{path}")
        duration = _f(video.get("duration")) or _f(info.get("format", {}).get("duration"))
        rate = _rate(video.get("avg_frame_rate")) or _rate(video.get("r_frame_rate"))
        nb = _i(video.get("nb_frames"))
        if duration <= 0 and nb > 0 and rate > 0:
            duration = nb / rate
        if duration <= 0:
            raise StudioError(f"无法确定视频时长：{path}")
        self.duration = duration
        self.fps = rate if rate > 0 else (nb / duration if nb else 30.0)
        self.audios = [s for s in info.get("streams", []) if s.get("codec_type") == "audio"]
        self.stream = video


def atomic_replace(tmp: str, dest: str) -> None:
    parent = os.path.dirname(os.path.abspath(dest))
    if parent:
        os.makedirs(parent, exist_ok=True)
    os.replace(tmp, dest)


class RawPipe:
    """把原始 RGBA 流交给一个 ffmpeg 进程。"""

    def __init__(self, cmd: Sequence[str]) -> None:
        try:
            self.proc = subprocess.Popen(list(cmd), stdin=subprocess.PIPE,
                                         stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        except OSError as exc:
            raise StudioError(f"无法启动 ffmpeg：{exc.strerror or exc}") from None
        self._stdin = self.proc.stdin

    def write(self, data) -> None:
        assert self._stdin is not None
        try:
            self._stdin.write(data)
        except BrokenPipeError:
            self._fail("编码进程提前退出")

    def close(self, what: str) -> None:
        if self._stdin is not None:
            try:
                self._stdin.close()
            except BrokenPipeError:
                pass
            self._stdin = None
        err = b""
        if self.proc.stderr is not None:
            err = self.proc.stderr.read()
        rc = self.proc.wait()
        if rc != 0:
            lines = err.decode("utf-8", "replace").strip().splitlines()
            tail = lines[-1] if lines else ""
            raise StudioError(what + (f"：{tail}" if tail else f"（退出码 {rc}）"))

    def _fail(self, what: str) -> None:
        err = b""
        if self.proc.stderr is not None:
            err = self.proc.stderr.read()
        try:
            self.proc.wait(timeout=10)
        except Exception:
            self.proc.kill()
        lines = err.decode("utf-8", "replace").strip().splitlines()
        tail = lines[-1] if lines else ""
        raise StudioError(what + (f"：{tail}" if tail else ""))


# ---------------------------------------------------------------------------
# 解码：一次只保留当前帧
# ---------------------------------------------------------------------------

class FrameDecoder:
    """把视频按顺序解码成 RGBA 字节。scale 在 ffmpeg 里做，Python 不存整段。"""

    def __init__(self, ffmpeg: str, path: str, width: int, height: int) -> None:
        self.width = width
        self.height = height
        self.nbytes = width * height * 4
        cmd = [ffmpeg, "-v", "error", "-i", path, "-an", "-sn", "-dn",
               "-vf", f"scale={width}:{height}:flags=bilinear,format=rgba",
               "-fps_mode", "passthrough", "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1"]
        try:
            self._proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        except OSError as exc:
            raise StudioError(f"无法启动 ffmpeg 解码 {path}：{exc.strerror or exc}") from None
        self._out = self._proc.stdout
        self.index = 0
        self.exhausted = False
        self._closed = False

    def next_frame(self) -> Optional[bytes]:
        if self.exhausted:
            return None
        assert self._out is not None
        data = self._out.read(self.nbytes)
        if len(data) < self.nbytes:
            self.exhausted = True
            if data:
                raise StudioError("视频解码提前结束，读到了不完整的一帧")
            return None
        self.index += 1
        return data

    def close(self) -> None:
        if self._closed:
            return
        self._closed = True
        if self._proc.poll() is None:
            self._proc.kill()
        try:
            if self._proc.stdout:
                self._proc.stdout.close()
            if self._proc.stderr:
                self._proc.stderr.close()
            self._proc.wait(timeout=10)
        except Exception:
            try:
                self._proc.kill()
                self._proc.wait(timeout=5)
            except Exception:
                pass

    def frame_at(self, index: int) -> bytes:
        if index < self.index - 1:
            raise StudioError("内部错误：解码器不能回退")
        frame = None
        while self.index <= index:
            frame = self.next_frame()
            if frame is None:
                raise StudioError(f"视频在第 {self.index} 帧结束，无法取第 {index} 帧")
        assert frame is not None
        return frame


class WebcamSampler:
    """摄像头按成片帧号顺序取样。素材短于成片时停在最后一帧。"""

    def __init__(self, ffmpeg: str, path: str, width: int, height: int) -> None:
        self.dec = FrameDecoder(ffmpeg, path, width, height)
        self._last: Optional[bytes] = None
        self._filled = 0

    def frame_for(self, out_index: int) -> Optional[bytes]:
        while self._filled <= out_index:
            nxt = self.dec.next_frame()
            if nxt is None:
                break
            self._last = nxt
            self._filled += 1
        return self._last

    def close(self) -> None:
        self.dec.close()


# ---------------------------------------------------------------------------
# 字幕：macOS CoreText。系统 ffmpeg 没有 drawtext / libass。
# ---------------------------------------------------------------------------

_CAPTION_JS = r"""
ObjC.import('AppKit');
function run(argv) {
  var text = argv[0];
  var maxW = parseInt(argv[1], 10);
  var fontSize = parseInt(argv[2], 10);
  var outPath = argv[3];
  var font = $.NSFont.fontWithNameSize('PingFang SC', fontSize);
  if (font.isNil()) font = $.NSFont.fontWithNameSize('PingFangSC-Regular', fontSize);
  if (font.isNil()) font = $.NSFont.systemFontOfSize(fontSize);
  var para = $.NSMutableParagraphStyle.alloc.init;
  para.alignment = $.NSTextAlignmentCenter;
  para.lineBreakMode = $.NSLineBreakByWordWrapping;
  var shadow = $.NSShadow.alloc.init;
  shadow.shadowOffset = $.NSMakeSize(0, -1);
  shadow.shadowBlurRadius = Math.max(2, Math.round(fontSize / 12));
  shadow.shadowColor = $.NSColor.colorWithSRGBRedGreenBlueAlpha(0, 0, 0, 0.9);
  var attrs = $.NSMutableDictionary.alloc.init;
  attrs.setObjectForKey(font, $.NSFontAttributeName);
  attrs.setObjectForKey($.NSColor.whiteColor, $.NSForegroundColorAttributeName);
  attrs.setObjectForKey(para, $.NSParagraphStyleAttributeName);
  attrs.setObjectForKey(shadow, $.NSShadowAttributeName);
  var s = $(text);
  var bounds = s.boundingRectWithSizeOptionsAttributes(
    $.NSMakeSize(maxW, 100000),
    $.NSStringDrawingUsesLineFragmentOrigin,
    attrs);
  var tw = Math.max(1, Math.ceil(bounds.size.width));
  var th = Math.max(1, Math.ceil(bounds.size.height));
  var padX = Math.round(fontSize * 0.55);
  var padY = Math.round(fontSize * 0.32);
  var radius = Math.round(fontSize * 0.38);
  var W = tw + padX * 2;
  var H = th + padY * 2;
  if ((W & 1) !== 0) W += 1;
  if ((H & 1) !== 0) H += 1;
  var rep = $.NSBitmapImageRep.alloc
    .initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(
      null, W, H, 8, 4, true, false, $.NSDeviceRGBColorSpace, 0, 0);
  var ctx = $.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep);
  $.NSGraphicsContext.saveGraphicsState;
  $.NSGraphicsContext.setCurrentContext(ctx);
  $.NSColor.colorWithSRGBRedGreenBlueAlpha(0.06, 0.07, 0.11, 0.74).setFill;
  $.NSBezierPath.bezierPathWithRoundedRectXRadiusYRadius(
    $.NSMakeRect(0, 0, W, H), radius, radius).fill;
  s.drawWithRectOptionsAttributes(
    $.NSMakeRect(padX, padY, tw, th),
    $.NSStringDrawingUsesLineFragmentOrigin, attrs);
  $.NSGraphicsContext.restoreGraphicsState;
  var png = rep.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $.NSDictionary.dictionary);
  if (png.isNil() || !png.writeToFileAtomically($(outPath), true)) {
    throw new Error('caption png write failed');
  }
  return JSON.stringify({w: W, h: H});
}
"""


class CaptionBank:
    """每种字幕文案只光栅化一次，结果是 RGBA 字节。"""

    def __init__(self, ffmpeg: str, work: str, frame_w: int) -> None:
        self.ffmpeg = ffmpeg
        self.work = work
        os.makedirs(work, exist_ok=True)
        self.max_w = max(32, int(frame_w * 0.86))
        self.font = max(16, min(64, frame_w // 28))
        self._js = os.path.join(work, "caption.js")
        with open(self._js, "w", encoding="utf-8") as f:
            f.write(_CAPTION_JS)
        self._cache: Dict[str, Tuple[bytes, int, int]] = {}

    def get(self, text: str) -> Optional[Tuple[bytes, int, int]]:
        if not text:
            return None
        hit = self._cache.get(text)
        if hit is not None:
            return hit
        png = os.path.join(self.work, f"cap-{len(self._cache):03d}.png")
        proc = run(["osascript", "-l", "JavaScript", self._js, text,
                    str(self.max_w), str(self.font), png], timeout=30)
        if proc.returncode != 0 or not os.path.isfile(png):
            detail = proc.stderr.decode("utf-8", "replace").strip()
            raise StudioError("字幕渲染失败（需要 macOS CoreText / osascript）"
                              + (f"：{detail}" if detail else ""))
        try:
            meta = json.loads(proc.stdout.decode("utf-8").strip() or "{}")
            w, h = int(meta["w"]), int(meta["h"])
        except (ValueError, KeyError, json.JSONDecodeError):
            raise StudioError("字幕渲染没有返回尺寸") from None
        raw = run([self.ffmpeg, "-v", "error", "-i", png,
                   "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1"], timeout=30)
        if raw.returncode != 0 or len(raw.stdout) != w * h * 4:
            raise StudioError("字幕 PNG 解成原始像素失败")
        self._cache[text] = (raw.stdout, w, h)
        return self._cache[text]


# ---------------------------------------------------------------------------
# 像素叠层（原地，只改被盖住的行）
# ---------------------------------------------------------------------------

def blit(dst: bytearray, dw: int, dh: int, src: bytes, sw: int, sh: int, x: int, y: int) -> None:
    """把 RGBA 图层按 alpha 叠到目标上。目标与图层都是行优先 RGBA。"""
    if x >= dw or y >= dh or x + sw <= 0 or y + sh <= 0:
        return
    x0 = max(0, x)
    y0 = max(0, y)
    x1 = min(dw, x + sw)
    y1 = min(dh, y + sh)
    for row in range(y0, y1):
        sy = row - y
        d0 = (row * dw + x0) * 4
        s0 = (sy * sw + (x0 - x)) * 4
        span = (x1 - x0) * 4
        block = src[s0:s0 + span]
        # 全不透明时直接覆盖，半透明才逐像素混合。
        if all(block[i] == 255 for i in range(3, span, 4)):
            dst[d0:d0 + span] = block
            continue
        for i in range(0, span, 4):
            a = block[i + 3]
            if a == 0:
                continue
            if a == 255:
                dst[d0 + i:d0 + i + 4] = block[i:i + 4]
                continue
            inv = 255 - a
            for c in range(3):
                dst[d0 + i + c] = (block[i + c] * a + dst[d0 + i + c] * inv + 127) // 255
            dst[d0 + i + 3] = 255


def _even(n: int) -> int:
    return n - (n % 2)


def pip_geometry(frame_w: int, frame_h: int, pad: int, cam_w: int, cam_h: int) -> Tuple[int, int, int, int]:
    target = max(32, _even(frame_w * PIP_WIDTH_NUM // PIP_WIDTH_DEN))
    target = min(target, _even(max(32, frame_w - 2 * pad - 2 * PIP_MARGIN)))
    tw = max(2, target)
    th = _even(max(2, int(round(tw * cam_h / max(1, cam_w)))))
    max_h = _even(max(2, frame_h - 2 * pad - 2 * PIP_MARGIN))
    if th > max_h and max_h >= 2:
        th = max_h
        tw = _even(max(2, int(round(th * cam_w / max(1, cam_h)))))
    x = max(0, frame_w - pad - PIP_MARGIN - tw)
    y = max(0, frame_h - pad - PIP_MARGIN - th)
    return tw, th, x, y


# ---------------------------------------------------------------------------
# 音频
# ---------------------------------------------------------------------------

def _atempo_chain(speed: float) -> str:
    """atempo 单级只接受 0.5..2，把 0.25..4 拆开。"""
    parts: List[str] = []
    remain = speed
    while remain > 2.0 + 1e-9:
        parts.append("atempo=2.0")
        remain /= 2.0
    while remain < 0.5 - 1e-9:
        parts.append("atempo=0.5")
        remain /= 0.5
    parts.append(f"atempo={remain:.8f}")
    return ",".join(parts)


def mix_audio(ffmpeg: str, info: VideoInfo, clip, dest_wav: str) -> bool:
    if not info.audios:
        return False
    duration = clip.out_duration
    span = clip.end - clip.start
    inputs: List[str] = []
    filters: List[str] = []
    for i in range(len(info.audios)):
        inputs += ["-ss", f"{clip.start:.6f}", "-t", f"{span:.6f}", "-i", info.path]
        chain = f"[{i}:a]aresample=48000,aformat=sample_fmts=s16:channel_layouts=stereo"
        if abs(clip.speed - 1.0) > 1e-6:
            chain += "," + _atempo_chain(clip.speed)
        chain += f",apad=whole_dur={duration:.6f},atrim=0:{duration:.6f},asetpts=PTS-STARTPTS[a{i}]"
        filters.append(chain)
    if len(info.audios) == 1:
        filters.append("[a0]anull[aout]")
    else:
        pads = "".join(f"[a{i}]" for i in range(len(info.audios)))
        filters.append(
            f"{pads}amix=inputs={len(info.audios)}:duration=first:normalize=0:dropout_transition=0[aout]")
    cmd = [ffmpeg, "-y", "-v", "error", *inputs, "-filter_complex", ";".join(filters),
           "-map", "[aout]", "-c:a", "pcm_s16le", "-ar", "48000", "-ac", "2", dest_wav]
    proc = run(cmd, timeout=max(60.0, duration * 8))
    if proc.returncode != 0 or not os.path.isfile(dest_wav) or os.path.getsize(dest_wav) < 64:
        detail = proc.stderr.decode("utf-8", "replace").strip().splitlines()
        tail = detail[-1] if detail else ""
        raise StudioError("混音失败" + (f"：{tail}" if tail else ""))
    return True


# ---------------------------------------------------------------------------
# 任务
# ---------------------------------------------------------------------------

class Job:
    def __init__(self, project_path: str, engine_name: str) -> None:
        self.project = load_project(project_path)
        self.engine = Engine(engine_name)
        if not os.path.isfile(self.project.input):
            raise StudioError(f"找不到源视频：{self.project.input}")
        self.info = VideoInfo(self.project.input)
        self.w, self.h = output_size(self.info.width, self.info.height, self.project.width)
        self.clip = resolve_clip(self.project, self.info.duration)
        self.trace = None
        if self.project.trace:
            if not os.path.isfile(self.project.trace):
                raise StudioError(f"找不到轨迹文件：{self.project.trace}")
            self.trace = load_trace(self.project.trace)
        from studio_project import ParamPlanner
        self.planner = ParamPlanner(self.project, self.trace, self.w, self.h)
        self.webcam: Optional[VideoInfo] = None
        if self.project.webcam:
            if not os.path.isfile(self.project.webcam):
                raise StudioError(f"找不到摄像头视频：{self.project.webcam}")
            self.webcam = VideoInfo(self.project.webcam)
        for warning in self.project.warnings:
            progress(f"注意：{warning}")
        if self.trace is not None and self.trace.clamped:
            progress(f"注意：轨迹里有 {self.trace.clamped} 个坐标超出 0..1，已钳制")

    def nframes(self) -> int:
        return self.clip.frame_count

    def frame_index_at(self, src_s: float) -> int:
        if src_s < self.clip.start or src_s >= self.clip.end:
            raise StudioError(
                f"--time {src_s:g} 不在剪辑范围 {self.clip.start:g}..{self.clip.end:g} 秒内")
        rel = (src_s - self.clip.start) / self.clip.speed
        index = int(math.floor(rel * self.clip.fps + 1e-9))
        return max(0, min(self.nframes() - 1, index))

    def source_index(self, out_index: int) -> int:
        last = max(0, int(math.floor((self.info.duration - 1e-6) * self.info.fps)))
        idx = int(math.floor(self.clip.source_time(out_index) * self.info.fps + 1e-9))
        if idx < 0:
            return 0
        return last if idx > last else idx


# ---------------------------------------------------------------------------
# 渲染循环
# ---------------------------------------------------------------------------

class Renderer:
    def __init__(self, job: Job, ffmpeg: str, work: str) -> None:
        self.job = job
        self.ffmpeg = ffmpeg
        self.work = work
        self.w = job.w
        self.h = job.h
        self.n = self.w * self.h
        self.src = (U32 * self.n)()
        self.dst = (U32 * self.n)()
        self.params = (U32 * N_PARAMS)()
        self.state = (U32 * N_STATE)()
        self.decoder = FrameDecoder(ffmpeg, job.info.path, self.w, self.h)
        self.cam: Optional[WebcamSampler] = None
        self.pip_box: Optional[Tuple[int, int, int, int]] = None
        if job.webcam is not None:
            pw, ph, px, py = pip_geometry(self.w, self.h, job.planner.padding,
                                          job.webcam.width, job.webcam.height)
            self.pip_box = (pw, ph, px, py)
            self.cam = WebcamSampler(ffmpeg, job.webcam.path, pw, ph)
        self.captions = CaptionBank(ffmpeg, work, self.w) if job.project.captions else None
        self._held: Optional[bytes] = None
        self._held_index = -1
        self._cursor = 0  # 下一帧输出序号；状态必须按这个顺序更新

    def close(self) -> None:
        self.decoder.close()
        if self.cam is not None:
            self.cam.close()

    def _engine(self, out_index: int, pixels: bool) -> None:
        src_i = self.job.source_index(out_index)
        if pixels:
            if src_i != self._held_index:
                self._held = self.decoder.frame_at(src_i)
                self._held_index = src_i
            assert self._held is not None
            ctypes.memmove(self.src, self._held, self.n * 4)
        else:
            # 预览追状态：尺寸不变，像素全 0，引擎仍按同样参数更新缩放和平滑。
            ctypes.memset(self.src, 0, self.n * 4)
        self.job.planner.fill_frame(self.params, self.job.clip, out_index)
        if int(self.params[2]) > MAX_TIME_MS:
            raise StudioError("输出时间超过 24 小时上限")
        rc = self.job.engine.render(self.src, self.dst, self.params, self.state)
        if rc != 1:
            raise StudioError(f"引擎 {self.job.engine.name} 拒绝了第 {out_index} 帧（render_frame 返回 {rc}）")

    def warmup(self, until: int) -> None:
        """把引擎状态重放到 until 之前。不解码画面，只用空帧。"""
        while self._cursor < until:
            self._engine(self._cursor, pixels=False)
            self._cursor += 1

    def frame(self, out_index: int) -> bytes:
        if out_index < self._cursor:
            raise StudioError("内部错误：不能回退渲染")
        if out_index > self._cursor:
            self.warmup(out_index)
        self._engine(out_index, pixels=True)
        self._cursor = out_index + 1
        buf = bytearray(memoryview(self.dst).cast("B"))
        self._overlay(buf, out_index)
        return buf

    def _overlay(self, buf: bytearray, out_index: int) -> None:
        if self.cam is not None and self.pip_box is not None:
            blob = self.cam.frame_for(out_index)
            if blob is not None:
                pw, ph, px, py = self.pip_box
                blit(buf, self.w, self.h, blob, pw, ph, px, py)
        if self.captions is not None:
            text = captions_at(self.job.project.captions, self.job.clip.source_time(out_index))
            layer = self.captions.get(text)
            if layer is not None:
                raw, cw, ch = layer
                cx = max(0, (self.w - cw) // 2)
                cy = max(0, self.h - ch - max(12, self.h // 28))
                blit(buf, self.w, self.h, raw, cw, ch, cx, cy)


def render_range(job: Job, ffmpeg: str, work: str, start: int, count: int, sink) -> None:
    renderer = Renderer(job, ffmpeg, work)
    try:
        if start:
            renderer.warmup(start)
        for k in range(count):
            blob = renderer.frame(start + k)
            sink(blob)
            done = k + 1
            if done == 1 or done == count or done % 30 == 0:
                progress(f"渲染 {done}/{count}")
    finally:
        renderer.close()


# ---------------------------------------------------------------------------
# 编码
# ---------------------------------------------------------------------------

def encode_mp4(ffmpeg: str, job: Job, work: str, dest: str) -> None:
    wav = None
    if job.project.audio:
        wav_path = os.path.join(work, "mix.wav")
        if mix_audio(ffmpeg, job.info, job.clip, wav_path):
            wav = wav_path
        else:
            progress("注意：源视频没有音轨，成片将不包含音频")
    cmd = [ffmpeg, "-y", "-v", "error",
           "-f", "rawvideo", "-pix_fmt", "rgba", "-s", f"{job.w}x{job.h}",
           "-r", str(job.clip.fps), "-i", "pipe:0"]
    if wav:
        cmd += ["-i", wav, "-map", "0:v:0", "-map", "1:a:0",
                "-c:a", "aac", "-b:a", "160k", "-ar", "48000", "-ac", "2"]
    else:
        cmd += ["-map", "0:v:0"]
    cmd += ["-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p",
            "-movflags", "+faststart", "-r", str(job.clip.fps), dest]
    pipe = RawPipe(cmd)

    def sink(blob: bytes) -> None:
        pipe.write(blob)

    try:
        render_range(job, ffmpeg, work, 0, job.nframes(), sink)
    except Exception:
        try:
            pipe.proc.kill()
        except Exception:
            pass
        raise
    pipe.close("MP4 编码失败")


def encode_gif(ffmpeg: str, job: Job, work: str, dest: str) -> None:
    raw_path = os.path.join(work, "frames.rgba")
    with open(raw_path, "wb") as raw:
        def sink(blob: bytes, fh=raw) -> None:
            fh.write(blob)
        render_range(job, ffmpeg, work, 0, job.nframes(), sink)
    palette = os.path.join(work, "palette.png")
    common = ["-f", "rawvideo", "-pix_fmt", "rgba", "-s", f"{job.w}x{job.h}",
              "-r", str(job.clip.fps), "-i", raw_path]
    gen = run([ffmpeg, "-y", "-v", "error", *common, "-vf", "palettegen=stats_mode=diff", palette], timeout=300)
    if gen.returncode != 0:
        detail = gen.stderr.decode("utf-8", "replace").strip().splitlines()
        raise StudioError("GIF 调色板生成失败" + (f"：{detail[-1]}" if detail else ""))
    use = run([ffmpeg, "-y", "-v", "error", *common, "-i", palette,
               "-lavfi", "paletteuse=dither=bayer:bayer_scale=3",
               "-r", str(job.clip.fps), dest], timeout=300)
    if use.returncode != 0 or not os.path.isfile(dest):
        detail = use.stderr.decode("utf-8", "replace").strip().splitlines()
        raise StudioError("GIF 编码失败" + (f"：{detail[-1]}" if detail else ""))


def write_png(ffmpeg: str, rgba: bytes, w: int, h: int, dest: str) -> None:
    cmd = [ffmpeg, "-y", "-v", "error",
           "-f", "rawvideo", "-pix_fmt", "rgba", "-s", f"{w}x{h}", "-i", "pipe:0",
           "-frames:v", "1", dest]
    try:
        proc = subprocess.run(cmd, input=rgba, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              timeout=30, check=False)
    except OSError as exc:
        raise StudioError(f"无法启动 ffmpeg：{exc.strerror or exc}") from None
    if proc.returncode != 0 or not os.path.isfile(dest):
        detail = proc.stderr.decode("utf-8", "replace").strip().splitlines()
        raise StudioError("PNG 编码失败" + (f"：{detail[-1]}" if detail else ""))


# ---------------------------------------------------------------------------
# 命令
# ---------------------------------------------------------------------------

def cmd_preview(project_path: str, output: str, engine_name: str, time_s: float) -> None:
    if time_s < 0:
        raise StudioError("--time 不能为负数")
    ffmpeg = tool("ffmpeg")
    tool("ffprobe")
    job = Job(project_path, engine_name)
    index = job.frame_index_at(time_s)
    work = tempfile.mkdtemp(prefix="studio-preview-")
    tmp = output + ".part.png"
    try:
        renderer = Renderer(job, ffmpeg, work)
        try:
            blob = renderer.frame(index)
        finally:
            renderer.close()
        write_png(ffmpeg, blob, job.w, job.h, tmp)
        atomic_replace(tmp, output)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)
        shutil.rmtree(work, ignore_errors=True)
    progress(f"预览已写入 {output}（{job.w}x{job.h}，源 {time_s:g}s，帧 {index}，引擎 {engine_name}）")


def cmd_export(project_path: str, output: str, engine_name: str) -> None:
    ext = os.path.splitext(output)[1].lower()
    if ext not in (".mp4", ".gif"):
        raise StudioError("导出只支持 .mp4 和 .gif")
    ffmpeg = tool("ffmpeg")
    tool("ffprobe")
    job = Job(project_path, engine_name)
    work = tempfile.mkdtemp(prefix="studio-export-")
    tmp = output + ".part" + ext
    try:
        progress(f"导出 {job.nframes()} 帧，{job.w}x{job.h}，{job.clip.fps} fps，引擎 {engine_name}")
        if ext == ".gif":
            encode_gif(ffmpeg, job, work, tmp)
        else:
            encode_mp4(ffmpeg, job, work, tmp)
        if not os.path.isfile(tmp) or os.path.getsize(tmp) == 0:
            raise StudioError("编码没有产生输出文件")
        atomic_replace(tmp, output)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)
        shutil.rmtree(work, ignore_errors=True)
    progress(f"已导出 {output}")


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="studio.py", description="双镜：用 Blood 或 Rust 引擎导出与预览")
    sub = p.add_subparsers(dest="cmd", required=True)
    ex = sub.add_parser("export", help="把工程导出为 mp4 或 gif")
    ex.add_argument("project")
    ex.add_argument("output")
    ex.add_argument("--engine", required=True, choices=ENGINES)
    pv = sub.add_parser("preview", help="渲染源视频某一秒的一帧 PNG")
    pv.add_argument("project")
    pv.add_argument("output")
    pv.add_argument("--engine", required=True, choices=ENGINES)
    pv.add_argument("--time", required=True, type=float)
    return p


def main(argv: Optional[Sequence[str]] = None) -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    if here not in sys.path:
        sys.path.insert(0, here)
    try:
        args = build_parser().parse_args(argv)
        if args.cmd == "export":
            cmd_export(args.project, args.output, args.engine)
        else:
            cmd_preview(args.project, args.output, args.engine, args.time)
    except StudioError as exc:
        eprint(f"错误：{exc}")
        return 1
    except BrokenPipeError:
        return 1
    except KeyboardInterrupt:
        eprint("错误：已中断")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
