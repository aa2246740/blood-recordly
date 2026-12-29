<img src="docs/icon.png" align="right" width="86" height="86" alt="双镜应用图标">

# 双镜

在 Mac 上录制操作演示，自动跟随鼠标、拉近点击位置，也可以指定手动焦点、添加字幕和画中画。默认使用「极速硬件」预览和导出 MP4，同一份工程也能切换到 Blood 或 Rust 进行比较。

这是参考 [Recordly](https://github.com/webadderallorg/Recordly) 制作的独立 macOS 项目。仓库名用来说明参考来源。应用使用自己的界面和项目格式。

## 选择运镜方式

选择「极速硬件」后，在光标设置里选「Recordly 连续跟镜」或「经典点击放大」。连续跟镜会提前推进，短时间内连续点击时保持放大，鼠标离开画面中心的安全区后镜头才跟进。经典模式在点击后放大，镜头停在点击位置。手动焦点始终优先。

原生导出器用 Rust 规划运镜，用 Metal 合成画面。导出 MP4 时，想尽快拿到成片可选「极速多核」，用电池时可选「低功耗硬件」。两者都无需 Python 或 FFmpeg。GIF 使用 Rust 兼容引擎，仍需 Python 和 FFmpeg。

## Blood 和 Rust 兼容引擎的 M1 MacBook Air 实测

在 16 GB 的 M1 Air 上，Rust 处理 1080p 和 4K 画面分别少用 **29.2% 和 22.3%** 的时间。Blood 规划一万次点击少用 **18.8%** 的时间。优化后交替导出 12 轮同一段 3 秒视频，Blood 中位用时 0.866 秒，Rust 0.882 秒。两版各有胜负，导出没有稳定赢家。

两版共用的导出流程已经优化。与各自的旧版相比，3 秒 1080p 含音频导出用时减少 **13.7%～18.0%**，8 秒带字幕和画中画的示例减少 **31.6%～32.1%**。全部 24 对成片逐字节相同。

有真人画中画时，可在导出窗口勾选「去掉画中画背景（ANE）」。同样开启抠像，8 秒示例指定 CPU 用 23.37 秒，指定 ANE 用 4.52 秒，系统自动选择用 4.58 秒。演示工程的卡通头像可能被漏掉，建议保留背景。详见[本机对照、逐帧检查和复现方法](docs/m1/)。

## 云端实测

Apple M5 Pro (Virtual) · macOS 26.6.2 · Blood 0.0.26 · Rust 1.101.0

| 任务 | Blood | Rust | 耗时中位数对比 |
| --- | ---: | ---: | --- |
| 1080p 画面处理 | 0.367 毫秒/帧 | 0.267 毫秒/帧 | Rust 用时少 27.2% |
| 4K 画面处理 | 1.587 毫秒/帧 | 1.092 毫秒/帧 | Rust 用时少 31.2% |
| 1080p 成片导出 · 3 秒视频 | 0.751 秒 | 0.743 秒 | 两版耗时接近 |
| 时间线 · 一万次点击 | 17.768 微秒 | 20.660 微秒 | Blood 用时少 14.0% |

表中数值越小越快。不同任务分开计量，不能相加排总分。[本次云测记录](docs/results.md)列出了测试提交、每轮耗时和输出核对方法。

同样输入一万次已整理的点击，生成 3,996 个运镜片段时，Blood 和 Rust 的速度分别是 [Recordly 原版分组函数](baseline/) 的 64.4 倍和 54.8 倍。三个版本的结果逐段匹配。这个倍数仅涵盖分组和排期，不代表整款应用或视频导出提速。

## 在 Mac 上使用

需要 Apple 芯片、macOS 15 或更高版本和 Xcode 命令行工具。构建时检测到 x264 静态库就会启用多核编码，缺少时使用 VideoToolbox。完整测试和兼容引擎还需要 Python 3.9 或更高版本、FFmpeg 和 ffprobe。以下命令从仓库根目录执行。

`make setup` 会优先使用已经安装的 [Blood 0.0.26](https://github.com/anomalyco/blood/releases/tag/v0.0.26) 和 [Rust 1.101.0](https://www.rust-lang.org/)。缺少指定版本时，它会将工具链下载到项目下的 `.build/tools/`，不会修改你的全局默认版本。

```sh
# 缺少 FFmpeg 时先执行 brew install ffmpeg
# 如需多核编码，可在构建前执行 brew install x264
make setup
make app
open .build/双镜.app
```

首次录屏时按系统提示允许屏幕录制。使用麦克风时还需单独授权。也可以导入已有视频，在时间线上设置开始和结束位置，调整缩放倍率、光标、留白和圆角。已有视频如果没有配套的鼠标轨迹，可以手动指定镜头焦点。

编辑器按需渲染预览帧，长素材的预览速度可能跟不上实时播放。保存工程时请一并保留原视频和轨迹文件。换引擎时直接打开同一个工程，导出时换个文件名，便于并排比较。

## 先用示例试一遍

| 录屏素材 | 自动放大点击位置，叠加指针、字幕和画中画 |
| --- | --- |
| ![模拟桌面中的开关](docs/demo-input.png) | ![双镜导出的点击特写](docs/demo-output.png) |

无需授予录屏权限。示例里的操作、摄像头小窗和终端信息均为本地生成的演示内容，与正式跑分分开。

```sh
make demo
open .build/demo/demo_blood.mp4
open .build/demo/demo_rust.mp4
```

试着把[示例工程](examples/demo/project.json)里的 `zoom` 从 `185` 改成 `130`，再运行一次 `make demo`。也可以生成一份可逐段修改的运镜方案，保留原项目。

```sh
python3 timeline/plan.py examples/demo/project.json .build/edited.duojing --engine blood
python3 scripts/studio.py export .build/edited.duojing .build/edited.mp4 --engine rust
```

这里刻意跨引擎读取同一份项目。命令行参数和工程字段见[导出说明](scripts/README.md)，离线工具链与示例生成见[构建说明](tools/README.md)。

## 各引擎的分工

| 功能 | 代码 |
| --- | --- |
| 点击分组、手动区间避让、镜头推进与拉远、指针平滑、波纹、裁切、取样、渐变背景、圆角、字幕与画中画混合 | [Blood](blood/) 和 [Rust](rust/) 分别实现 |
| 录屏、光标采集、工程编辑与预览界面 | 共用 [macOS 原生应用](mac/) |
| 连续跟镜和经典镜头规划 | [Rust 运镜](rust/src/camera.rs) |
| 硬件预览和 MP4 导出 | [原生导出器](mac/Tools/NativeExporter.swift) |
| Blood 和 Rust 兼容引擎的文件读取、时间轴和媒体编解码 | [导出工具](scripts/) 和 FFmpeg |
| 把相邻点击整理成可编辑的运镜片段 | [时间线工具](timeline/) 调用所选引擎 |

每次导出使用一个引擎。没有尝试复制上游的登录、云端发布、协作、订阅、自动转写或智能遮挡服务，也没有移植 Windows 和 Linux 客户端。参见[功能来源与差异](docs/origin.md)和[画面接口](docs/engine.md)。

## 复现实验

```sh
make test
make quick
make bench
python3 bench/zoom_bench.py
# 与 Recordly 对照时还需 Node.js 22.13 或更高版本
python3 baseline/run.py
```

快速检查适合确认整套流程能跑通。正式实验要先比对状态、像素和解码后的视频，再看多轮耗时。详细参数见[实验方法](bench/)。

- 每帧耗时只计引擎调用，分别测 1080p 和 4K。
- 整段导出使用 3 秒的 1080p 带音轨素材，计入进程启动、读写、解码和编码。
- 时间线单独测处理一万次点击并生成运镜建议的耗时。
- [原版对照](baseline/)直接运行固定版本的 Recordly 时间线函数。三版先逐段比对时间和焦点，计时只比较已获得点击列表后的工作。这个结果不能用来估计整个应用的提速。

## 许可

源码按 [AGPL-3.0](LICENSE.md) 提供。外部工具遵循各自许可证。该项目与 Recordly 官方没有隶属关系。
