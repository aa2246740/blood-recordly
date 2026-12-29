# 导出与预览

在 Apple 芯片 Mac 上运行 `make engines` 后，可以直接用原生导出器，也可以通过 `studio.py --engine metal` 调用。硬件导出器和预览共用 Rust 轨迹、Metal 合成和 CoreText 字幕。MP4 采用 H.264、NV12 视频范围和 BT.709 标记。

```sh
.build/duojing-export warmup
.build/duojing-export export 工程.json 成片.mp4 --camera recordly --dump-camera 运镜.json
.build/duojing-export preview 工程.json 预览.png --camera classic --time 1.25
python3 scripts/studio.py export 工程.json 成片.mp4 --engine metal --camera recordly --encoder auto
.build/duojing-export export 工程.json 多核.mp4 --encoder x264
.build/duojing-export export 工程.json 均衡.mp4 --encoder balanced
.build/duojing-export export 工程.json 省电.mp4 --encoder vt
```

`--encoder` 只影响本次 MP4 导出。默认的 `auto` 优先用编译时静态链接的 x264，缺少时使用 VideoToolbox。指定 `x264` 会强制使用极速多核编码，`balanced` 开启 CABAC 与 `superfast` 均衡压缩并把索引写到片头（两者在未编入 x264 时会提示错误）。指定 `vt` 会强制使用低功耗硬编。命令行会在标准错误中显示实际编码器和分段数。

极速多核模式使用 CRF 20 和 CAVLC，优先兼顾速度与屏幕文字清晰度；均衡压缩模式启用 `superfast`、CABAC 与 `subme=1`，可将体积压小一半以上且同时把 MP4 索引写到片头。无画中画且至少 360 帧时，分成两段并行解码、合成和编码。每段从独立关键帧开始，整个文件仍然只有一条 H.264 视频轨道。短片、画中画和抠像采用连续处理。极速多核模式的 MP4 索引写在片尾，可以省去收尾时重写整片的开销。若要上传后边下载边播，可选 `balanced` 或 `vt` 将索引写到片头。

`--camera` 仅覆盖当前调用。没有指定时读取工程的 `cameraMode`，缺省值为 `recordly`。连续模式使用成片的时间轴，将间隔不超过 2.5 秒的点击分组。每组提前推进，拉远时锁定跟随目标。手动焦点区间保留给手动镜头。经典模式沿用点击后的放大曲线。两种模式都遵循工程的目标倍率。

`--dump-camera` 输出逐帧 JSON 数组。时间以成片毫秒计，坐标以左上角为原点归一化。焦点是完整放大时的锚点，`scale` 是该帧实际倍率。`click_age_ms` 为 -1 时不画点击波纹。C 接口见 [CameraTrack.h](../mac/Tools/CameraTrack.h)。

构建时会执行一次 `warmup`，默认把 Metal 缓存放在用户缓存目录下的 `shuangjing` 中，可用 `DUOJING_METAL_CACHE` 指定其他目录。原生导出器在标准输出报告秒数。解码、GPU、编码和写入并行工作，分项耗时不能相加。硬件不支持指定编码时会提示错误。

## 兼容引擎

`scripts/studio.py` 用 Python 调度时间轴和 FFmpeg。所选的 Blood 或 Rust 引擎先用 `render_frame` 绘制主画面，再用 `blit_rgba` 依次叠加摄像头和字幕。

需要 Python 3.9 或更高版本（只用标准库）以及 PATH 中的 `ffmpeg` 和 `ffprobe`。导出 MP4 需要 FFmpeg 支持 `libx264`，烧录字幕还需要 macOS 自带的 `osascript` 和 AppKit。两端的像素混合均无第三方依赖。

首次使用或更新引擎后，在仓库根目录执行 `make engines`，用 Blood 0.0.26 和 Rust 1.101.0 生成 `.build/blood.dylib` 和 `.build/rust.dylib`。旧版动态库缺少 `blit_rgba`，需要重新编译。

## 命令

在仓库根目录执行。

```sh
python3 scripts/studio.py export 工程.json 成片.mp4 --engine blood
python3 scripts/studio.py export 工程.json 成片.gif --engine rust
python3 scripts/studio.py preview 工程.json 一帧.png --engine rust --time 1.25
```

`--engine blood` 和 `--engine rust` 保留经典放大。用 `metal` 导出 GIF 时会切换到 Rust。导出 `.mp4` 使用 H.264，导出 `.gif` 使用调色板。`--time` 是源视频上的秒数。预览时间刚好在剪辑末尾或因舍入超出不超过 1 毫秒时，显示最后一帧。

## 真人画中画抠像

先运行 `make app` 编译 Vision 模块。在工程里设置 `webcam`，再选择是否去掉背景。

```sh
python3 scripts/studio.py export 工程.json 抠像.mp4 --engine rust --cutout ane
```

`--cutout` 省略时保留摄像头原画。可以指定 `ane`、`cpu`、`gpu`，也可以用 `auto` 由系统调度。指定设备只影响 Vision 人物分割的主阶段。如果系统未提供所选设备，会提示错误。普通导出和单帧预览不加载这个模块。

导出时按画中画实际尺寸推理，用预测的遮罩乘以原图透明度。头发和耳机等边缘可能有误差，卡通形象容易被漏掉。兼容引擎在整段都没有识别到前景时会停止导出。硬件引擎直接对摄像头视频帧做分割，画面中没有人物时可能看不到画中画。

## 输出和取消

编码成功后才会原子替换已有输出。按 Ctrl+C 或从界面中断导出时，原生导出器会取消全部分段并清理临时目录。兼容引擎会停止 FFmpeg 进程并清理 `.part` 文件和临时目录。

进度和提示在标准错误，一行一条。失败也写到标准错误，以中文说明原因，退出码为 1。

## 工程

UTF-8 的 JSON，扩展名 `.json` 或 `.duojing`。除了 `input`，字段都可以省略。相对路径相对工程文件所在目录，也接受绝对路径。

| 字段 | 含义 | 默认 |
| --- | --- | --- |
| `input` | 源视频 | 必填 |
| `trace` | 鼠标轨迹 CSV | 不画光标 |
| `start` / `end` | 源视频上的剪辑区间，秒，含头不含尾。`end` 为 0 表示到结尾 | 0 / 0 |
| `speed` | 播放速度，0.25 到 4 | 1 |
| `fps` | 成片帧率，1 到 60 | 30 |
| `width` | 输出宽度。0 保持原始偶数尺寸，否则按宽度等比缩放 | 0 |
| `zoom` | 点击放大的目标百分比，100 到 400 | 175 |
| `padding` / `radius` | 留白和圆角，输出像素，超过引擎上限会被截断 | 32 / 20 |
| `top` / `bottom` | 背景上下颜色，`#RRGGBB` | `#4657BA` / `#181531` |
| `smoothing` | 光标平滑，0 到 95 | 65 |
| `cursor` | 是否画光标 | true |
| `autoZoom` | 是否自动推进 | true |
| `cameraMode` | 硬件引擎的运镜方式，`recordly` 连续跟镜或 `classic` 点击放大 | `recordly` |
| `audio` | 是否保留并混合全部音轨 | true |
| `manual` | 手动焦点 `[{start,end,x,y}]`，归一化坐标，区间内隐藏光标 | `[]` |
| `captions` | 字幕 `[{start,end,text}]`，时间是源视频秒数 | `[]` |
| `webcam` | 外部摄像头视频，叠在画面右下角 | 省略 |

轨迹 CSV 第一行必须是 `time_ms,x,y,click`。`time_ms` 是从源视频起点计的整数毫秒，不能倒退。`x`、`y` 是左上角为原点的 0 到 1。`click` 为 1 表示这一行是一次点击。没有轨迹时不画光标，手动焦点仍然有效。

示例见 [examples/demo/project.json](../examples/demo/project.json)。

## 图层混合

两个引擎的 [`blit_rgba` 接口](../docs/engine.md#字幕与画中画) 接收互不重叠、按行紧密排列的小端 RGBA 数组，长度按像素计。宽高必须为正，长度必须等于各自的宽乘高。成功返回 1，完全在画面外也算成功。尺寸或长度无效时返回 0，目标保持原样。

摄像头画面缩到成片宽度的约 22%，贴在留白内侧的右下角。字幕用 macOS AppKit（`osascript` 调 JXA）按文案各画一次，再叠到底部居中。无需 FFmpeg 的 `drawtext` 和 `libass`。

Python 直接复用解码和渲染缓冲区。`Renderer.frame()` 返回的视图会在下一帧更新，若要保留这一帧，请先用 `bytes()` 复制。

## 时间轴与音频

主画面与摄像头共用源时间轴。成片第 `i` 帧（从 0 开始）对应源视频的 `start + i × speed / fps` 秒。FFmpeg 按实际显示时间戳取样，变帧率录屏保持当前画面直到下一帧出现。摄像头素材提前结束时，停在最后一帧。

点击放大的节奏跟着成片时间走。预览时只重放之前的光标平滑和点击状态，解码器直接定位到目标时间附近的关键帧。

`audio` 为真时，源里的每条音轨都会裁到剪辑区间、按速度伸缩，再混成一条 48 kHz 立体声。没有音轨就只出画面。GIF 不带声音。

MP4 边渲染边送进一个编码进程，不把整段原始像素写到磁盘。macOS 版通过本机 Unix 套接字传帧，使用 1 MiB 缓冲区，不监听网络端口。系统拒绝调整缓冲区时使用普通管道。多帧导出时由一个后台线程提前绘制字幕，合成顺序不变。GIF 需要先统计调色板，原始帧会写到临时目录，用完即删。

## 测试

```sh
python3 scripts/test_studio.py
make test-native
```

测试会加载两个真实引擎，核对像素混合、变帧率取样、摄像头同步、片尾预览和取消清理。双音轨样本会检查导出后是否同时保留 440 Hz 和 660 Hz。测试不跑完整基准。
