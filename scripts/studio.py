#!/usr/bin/env python3
"""双镜导出与预览。

Blood 或 Rust 引擎用 render_frame 绘制画面，用 blit_rgba 叠加画中画与字幕。
本脚本负责调度解码、渲染、字幕光栅化、混音和编码。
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
import signal
import socket
import subprocess
import sys
import tempfile
from concurrent.futures import Future, ThreadPoolExecutor
from typing import Dict, List, Optional, Sequence, Tuple

from studio_project import (
    FLAG_CLICK,
    MAX_TIME_MS,
    N_PARAMS,
    N_STATE,
    Clip,
    caption_segments,
    captions_at,
    load_project,
    load_trace,
    output_size,
    resolve_clip,
)

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENGINES = ("blood", "rust")
MASK_DEVICES = {"auto": 0, "ane": 1, "cpu": 2, "gpu": 3}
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
            blit = lib.blit_rgba
        except AttributeError:
            raise StudioError(f"引擎 {self.path} 缺少 render_frame 或 blit_rgba，请重新执行 make engines") from None
        fn.argtypes = [U32Ptr, ctypes.c_size_t, U32Ptr, ctypes.c_size_t,
                       U32Ptr, ctypes.c_size_t, U32Ptr, ctypes.c_size_t]
        fn.restype = ctypes.c_int32
        self._fn = fn
        blit.argtypes = [U32Ptr, ctypes.c_size_t, U32Ptr, ctypes.c_size_t,
                         U32, U32, U32, U32, ctypes.c_int32, ctypes.c_int32]
        blit.restype = ctypes.c_int32
        self._blit = blit

    def render(self, src, dst, params, state) -> int:
        return int(self._fn(src, len(src), dst, len(dst), params, N_PARAMS, state, N_STATE))

    def blit(self, dst: ctypes.Array, dw: int, dh: int, src: ctypes.Array,
             sw: int, sh: int, x: int, y: int) -> None:
        rc = self._blit(src, len(src), dst, len(dst), sw, sh, dw, dh, x, y)
        if rc != 1:
            raise StudioError(f"引擎 {self.name} 无法叠加 {sw}x{sh} 图层（blit_rgba 返回 {rc}）")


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
        self.audios = [s for s in info.get("streams", []) if s.get("codec_type") == "audio"]
        self.stream = video


def atomic_replace(tmp: str, dest: str) -> None:
    parent = os.path.dirname(os.path.abspath(dest))
    if parent:
        os.makedirs(parent, exist_ok=True)
    os.replace(tmp, dest)


def stop_pipe(proc: subprocess.Popen) -> None:
    """取消时先停掉子进程，再关管道，避免 MP4 的 stdin 在刷新时卡住。"""
    if proc.poll() is None:
        proc.kill()
    for stream in (proc.stdin, proc.stdout, proc.stderr):
        if stream is not None:
            try:
                stream.close()
            except ConnectionError:
                pass
    proc.wait()


def video_pipe(cmd: Sequence[str], *, encode: bool) -> subprocess.Popen:
    """在 macOS 上用本机套接字传 RGBA，避免每帧被小管道反复阻塞。"""
    def launch(stream):
        if encode:
            return subprocess.Popen(cmd, stdin=stream, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        return subprocess.Popen(cmd, stdout=stream, stderr=subprocess.PIPE)

    if sys.platform != "darwin":
        return launch(subprocess.PIPE)
    reader, writer = socket.socketpair()
    with reader, writer:
        try:
            writer.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 1 << 20)
            reader.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 20)
        except OSError:
            return launch(subprocess.PIPE)
        # 子进程只继承自己的一端。父端随原有的 stdin/stdout 关闭，负责发送 EOF。
        if encode:
            proc = launch(reader)
            proc.stdin = os.fdopen(writer.detach(), "wb")
        else:
            proc = launch(writer)
            proc.stdout = os.fdopen(reader.detach(), "rb")
        return proc


# ---------------------------------------------------------------------------
# 解码：主画面和摄像头共用同一条源时间轴
# ---------------------------------------------------------------------------

class FrameDecoder:
    """按时间戳取样，直接读进引擎的 RGBA 数组。下一次读取会复用同一块内存。"""

    def __init__(self, ffmpeg: str, info: VideoInfo, width: int, height: int,
                 clip: Clip, hold_last: bool = False) -> None:
        self.ffmpeg = ffmpeg
        self.info = info
        self.clip = clip
        self.width = width
        self.height = height
        self.hold_last = hold_last
        self._pixels = (U32 * (width * height))()
        self._proc: Optional[subprocess.Popen] = None
        self.index = 0

    def _start(self, index: int) -> None:
        # 从目标时间之前的关键帧开始，保留原始时间戳和跨过剪辑起点的静止帧。
        start = self.clip.source_time(index)
        if self.hold_last:
            start = min(start, max(0.0, self.info.duration - 1e-6))
        # 时间基取输出帧率的整数倍，避免 1/30 秒等边界被微秒舍入推迟一帧。
        ticks = self.clip.fps * 1_000_000
        # 源帧只从其时间戳之后的第一个采样点生效。相邻采样点相隔 speed / fps 秒。
        filters = [
            f"settb=1/{ticks}", f"setpts=PTS-{round(start * ticks)}",
            f"fps={self.clip.fps}/{self.clip.speed}:start_time=0:round=up",
            f"scale={self.width}:{self.height}:flags=bilinear", "format=rgba",
        ]
        if self.hold_last:
            filters.insert(0, "tpad=stop_mode=clone:stop=-1")
        cmd = [self.ffmpeg, "-v", "error", "-copyts", "-start_at_zero", "-noaccurate_seek",
               "-ss", f"{max(0.0, start - 0.001):.6f}", "-i", self.info.path,
               "-map", "0:v:0", "-vf", ",".join(filters), "-frames:v", str(self.clip.frame_count - index),
               "-fps_mode", "passthrough", "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1"]
        try:
            self._proc = video_pipe(cmd, encode=False)
        except OSError as exc:
            raise StudioError(f"无法启动 ffmpeg 解码 {self.info.path}：{exc.strerror or exc}") from None
        self.index = index

    def frame_at(self, index: int) -> ctypes.Array:
        if self._proc is None:
            self._start(index)
        if index < self.index - 1:
            raise StudioError("内部错误：解码器不能回退")
        assert self._proc is not None and self._proc.stdout is not None
        while self.index <= index:
            if self._proc.stdout.readinto(self._pixels) != ctypes.sizeof(self._pixels):
                detail = self._proc.stderr.read().decode("utf-8", "replace").strip().splitlines()
                raise StudioError(f"无法解码第 {self.index} 帧" + (f"：{detail[-1]}" if detail else ""))
            self.index += 1
        return self._pixels

    def close(self) -> None:
        if self._proc is not None:
            stop_pipe(self._proc)
            self._proc = None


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
        self._cache: Dict[str, Tuple[ctypes.Array, int, int]] = {}
        self._pending: Dict[str, Future] = {}
        self._worker: Optional[ThreadPoolExecutor] = None

    def prepare(self, job: Job, start: int, count: int) -> None:
        """导出时让一个后台线程提前画字幕。只预览一帧时按需绘制。"""
        self._worker = ThreadPoolExecutor(max_workers=1)
        for seg in caption_segments(job.project.captions, job.clip):
            frame = max(start, math.ceil(seg.t0 * job.clip.fps))
            if frame >= start + count or frame >= seg.t1 * job.clip.fps:
                continue
            if seg.text not in self._pending:
                self._pending[seg.text] = self._worker.submit(self._draw, seg.text, len(self._pending))

    def close(self) -> None:
        if self._worker:
            self._worker.shutdown(cancel_futures=True)

    def get(self, text: str) -> Optional[Tuple[ctypes.Array, int, int]]:
        if not text:
            return None
        hit = self._cache.get(text)
        if hit is not None:
            return hit
        pending = self._pending.pop(text, None)
        layer = pending.result() if pending else self._draw(text, len(self._cache) + len(self._pending))
        self._cache[text] = layer
        return layer

    def _draw(self, text: str, index: int) -> Tuple[ctypes.Array, int, int]:
        png = os.path.join(self.work, f"cap-{index:03d}.png")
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
        return (U32 * (w * h)).from_buffer_copy(raw.stdout), w, h


# ---------------------------------------------------------------------------
# 画中画布局
# ---------------------------------------------------------------------------

class PersonMask:
    """只在主动选择抠像时加载 Vision。画中画与字幕仍由所选引擎合成。"""

    def __init__(self, device: str) -> None:
        try:
            self.lib = ctypes.CDLL(os.path.join(REPO_ROOT, ".build", "person_mask.dylib"))
        except OSError as exc:
            raise StudioError(f"无法加载人物抠像模块，请先执行 make app：{exc}") from None
        self.lib.mask_create.argtypes = [ctypes.c_int32]
        self.lib.mask_create.restype = ctypes.c_void_p
        self.lib.mask_apply.argtypes = [ctypes.c_void_p, U32Ptr, ctypes.c_size_t, ctypes.c_int32, ctypes.c_int32]
        self.lib.mask_apply.restype = ctypes.c_int32
        self.lib.mask_release.argtypes = [ctypes.c_void_p]
        self.lib.mask_release.restype = None
        self.handle = self.lib.mask_create(MASK_DEVICES[device])
        self.has_foreground = False
        if not self.handle:
            raise StudioError(f"本机 Vision 不支持使用 {device.upper()} 抠像，请改用自动选择或关闭抠像")

    def apply(self, pixels: ctypes.Array, width: int, height: int) -> None:
        status = self.lib.mask_apply(self.handle, pixels, len(pixels), width, height)
        if not status:
            raise StudioError("Vision 人物抠像失败，请关闭抠像后重试")
        self.has_foreground |= status == 2

    def close(self) -> None:
        if self.handle:
            self.lib.mask_release(self.handle)
            self.handle = None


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
    inputs = ["-ss", f"{clip.start:.6f}", "-t", f"{span:.6f}", "-i", info.path]
    filters: List[str] = []
    for i in range(len(info.audios)):
        chain = f"[0:a:{i}]aresample=48000,aformat=sample_fmts=s16:channel_layouts=stereo"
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
    def __init__(self, project_path: str, engine_name: str, cutout: Optional[str] = None) -> None:
        self.project = load_project(project_path)
        if cutout and not self.project.webcam:
            raise StudioError("人物抠像需要先添加画中画视频")
        self.cutout = cutout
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
        # 界面把播放头四舍五入到毫秒，允许片尾略微越界。
        if not math.isfinite(src_s) or src_s < self.clip.start or src_s > self.clip.end + 1e-3:
            raise StudioError(
                f"--time {src_s:g} 不在剪辑范围 {self.clip.start:g}..{self.clip.end:g} 秒内")
        rel = (src_s - self.clip.start) / self.clip.speed
        index = int(math.floor(rel * self.clip.fps + 1e-9))
        return max(0, min(self.nframes() - 1, index))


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
        self.dst = (U32 * self.n)()
        self._view = memoryview(self.dst).cast("B")
        self.params = (U32 * N_PARAMS)()
        self.state = (U32 * N_STATE)()
        self.decoder = FrameDecoder(ffmpeg, job.info, self.w, self.h, job.clip)
        self.cam: Optional[FrameDecoder] = None
        self.pip_box: Optional[Tuple[int, int, int, int]] = None
        if job.webcam is not None:
            pw, ph, px, py = pip_geometry(self.w, self.h, job.planner.padding,
                                          job.webcam.width, job.webcam.height)
            self.pip_box = (pw, ph, px, py)
            self.cam = FrameDecoder(ffmpeg, job.webcam, pw, ph, job.clip, hold_last=True)
        self.captions = CaptionBank(ffmpeg, work, self.w) if job.project.captions else None
        self.mask = PersonMask(job.cutout) if job.cutout else None
        self._cursor = 0  # 下一帧输出序号；状态必须按这个顺序更新

    def close(self) -> None:
        self.decoder.close()
        if self.cam is not None:
            self.cam.close()
        if self.mask is not None:
            self.mask.close()
        if self.captions is not None:
            self.captions.close()

    def _engine(self, out_index: int, src: ctypes.Array) -> None:
        self.job.planner.fill_frame(self.params, self.job.clip, out_index)
        if int(self.params[2]) > MAX_TIME_MS:
            raise StudioError("输出时间超过 24 小时上限")
        rc = self.job.engine.render(src, self.dst, self.params, self.state)
        if rc != 1:
            raise StudioError(f"引擎 {self.job.engine.name} 拒绝了第 {out_index} 帧（render_frame 返回 {rc}）")

    def warmup(self, until: int) -> None:
        """仅重放引擎的 8 个状态值，避免预览时渲染之前的整段画面。"""
        p, state = self.params, self.state
        while self._cursor < until:
            self.job.planner.fill_frame(p, self.job.clip, self._cursor)
            # 与两端 render_frame 相同的 Q8 平滑和点击更新，首帧直接使用原始坐标。
            smooth = p[11] if state[0] else 0
            state[0], state[1] = 1, p[2]
            for axis in (0, 1):
                old, raw = state[2 + axis], p[3 + axis] * 256
                state[2 + axis] = (old * smooth + raw * (100 - smooth) + 50) // 100
            if p[5] & FLAG_CLICK:
                state[4], state[5], state[6], state[7] = 1, p[2], p[3], p[4]
            self._cursor += 1

    def frame(self, out_index: int) -> memoryview:
        """返回当前帧的视图，下一次渲染前需写出或复制。"""
        if out_index < self._cursor:
            raise StudioError("内部错误：不能回退渲染")
        if out_index > self._cursor:
            self.warmup(out_index)
        self._engine(out_index, self.decoder.frame_at(out_index))
        self._cursor = out_index + 1
        self._overlay(out_index)
        return self._view

    def _overlay(self, out_index: int) -> None:
        if self.cam is not None and self.pip_box is not None:
            blob = self.cam.frame_at(out_index)
            pw, ph, px, py = self.pip_box
            if self.mask is not None:
                self.mask.apply(blob, pw, ph)
            self.job.engine.blit(self.dst, self.w, self.h, blob, pw, ph, px, py)
        if self.captions is not None:
            text = captions_at(self.job.project.captions, self.job.clip.source_time(out_index))
            layer = self.captions.get(text)
            if layer is not None:
                raw, cw, ch = layer
                cx = max(0, (self.w - cw) // 2)
                cy = max(0, self.h - ch - max(12, self.h // 28))
                self.job.engine.blit(self.dst, self.w, self.h, raw, cw, ch, cx, cy)


def render_range(job: Job, ffmpeg: str, work: str, start: int, count: int, sink) -> None:
    renderer = Renderer(job, ffmpeg, work)
    try:
        if renderer.captions is not None and count > 1:
            renderer.captions.prepare(job, start, count)
        if start:
            renderer.warmup(start)
        for k in range(count):
            blob = renderer.frame(start + k)
            sink(blob)
            done = k + 1
            if done == 1 or done == count or done % 30 == 0:
                progress(f"渲染 {done}/{count}")
        if renderer.mask and not renderer.mask.has_foreground:
            raise StudioError("画中画里没有识别到人物，请改用真人视频或关闭抠像")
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
    try:
        proc = video_pipe(cmd, encode=True)
    except OSError as exc:
        raise StudioError(f"无法启动 ffmpeg：{exc.strerror or exc}") from None
    try:
        assert proc.stdin is not None and proc.stderr is not None
        try:
            render_range(job, ffmpeg, work, 0, job.nframes(), proc.stdin.write)
            proc.stdin.close()
        except ConnectionError:
            raise StudioError("MP4 编码进程提前退出") from None
        err = proc.stderr.read()
        if proc.wait() != 0:
            lines = err.decode("utf-8", "replace").strip().splitlines()
            raise StudioError("MP4 编码失败" + (f"：{lines[-1]}" if lines else ""))
    finally:
        stop_pipe(proc)


def encode_gif(ffmpeg: str, job: Job, work: str, dest: str) -> None:
    raw_path = os.path.join(work, "frames.rgba")
    with open(raw_path, "wb") as raw:
        render_range(job, ffmpeg, work, 0, job.nframes(), raw.write)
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


def write_png(ffmpeg: str, rgba: memoryview, w: int, h: int, dest: str) -> None:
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


def cmd_export(project_path: str, output: str, engine_name: str, cutout: Optional[str] = None) -> None:
    ext = os.path.splitext(output)[1].lower()
    if ext not in (".mp4", ".gif"):
        raise StudioError("导出只支持 .mp4 和 .gif")
    ffmpeg = tool("ffmpeg")
    tool("ffprobe")
    job = Job(project_path, engine_name, cutout)
    if cutout:
        progress(f"画中画人物抠像已开启，Vision 主阶段使用 {cutout.upper()}")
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
    p = argparse.ArgumentParser(prog="studio.py", description="双镜视频导出与预览")
    sub = p.add_subparsers(dest="cmd", required=True)
    ex = sub.add_parser("export", help="把工程导出为 mp4 或 gif")
    ex.add_argument("project")
    ex.add_argument("output")
    ex.add_argument("--engine", required=True, choices=(*ENGINES, "metal"))
    ex.add_argument("--cutout", choices=MASK_DEVICES, help="移除画中画背景，选择 Vision 主阶段设备")
    pv = sub.add_parser("preview", help="渲染源视频某一秒的一帧 PNG")
    pv.add_argument("project")
    pv.add_argument("output")
    pv.add_argument("--engine", required=True, choices=(*ENGINES, "metal"))
    pv.add_argument("--time", required=True, type=float)
    for command in (ex, pv):
        command.add_argument("--camera", choices=("recordly", "classic"), help="硬件引擎的运镜模式")
    ex.add_argument("--encoder", choices=("auto", "x264", "balanced", "vt"), help="MP4 编码方式，自动、极速多核、均衡压缩或省电硬编")
    ex.add_argument("--dump-camera", help="将硬件引擎的逐帧运镜数据写入 JSON")
    return p


def run_metal(args: argparse.Namespace) -> int:
    executable = os.path.join(REPO_ROOT, ".build", "duojing-export")
    command = [executable, args.cmd, args.project, args.output]
    if args.camera:
        command.extend(["--camera", args.camera])
    if args.cmd == "preview":
        command.extend(["--time", str(args.time)])
    else:
        if args.encoder:
            command.extend(["--encoder", args.encoder])
        if args.cutout:
            command.extend(["--cutout", args.cutout])
        if args.dump_camera:
            command.extend(["--dump-camera", args.dump_camera])
    try:
        os.execv(executable, command)
    except OSError as error:
        raise StudioError(f"无法启动硬件导出器，请先执行 make engines（{error.strerror}）") from None


def main(argv: Optional[Sequence[str]] = None) -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    if here not in sys.path:
        sys.path.insert(0, here)
    try:
        args = build_parser().parse_args(argv)
        if args.engine == "metal":
            if args.cmd == "preview" or not args.output.lower().endswith(".gif"):
                return run_metal(args)
            args.engine = "rust"
            progress("GIF 使用 Rust 引擎和经典点击放大。")
        if getattr(args, "encoder", None):
            raise StudioError("指定编码方式需要使用 --engine metal 导出 MP4")
        if args.camera == "recordly" or getattr(args, "dump_camera", None):
            raise StudioError("连续跟镜与轨迹导出需要使用 --engine metal 和 MP4 或 PNG")
        if args.cmd == "export":
            cmd_export(args.project, args.output, args.engine, args.cutout)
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
    # 从界面取消和命令行中断都走 KeyboardInterrupt，执行清理管道与临时文件的 finally。
    signal.signal(signal.SIGINT, signal.default_int_handler)
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    sys.exit(main())
