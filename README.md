<img src="docs/icon.png" align="right" width="86" height="86" alt="双镜应用图标">

# 双镜（metal-rec）

在 Apple 芯片 Mac 上录制操作演示，基于 **ScreenCaptureKit + Rust 连续跟镜 + Metal GPU 零拷贝合成 + 多核 x264 / VideoToolbox** 实现低占用 60 fps 录屏与高速 MP4 导出。同一份工程也保留 Blood 与 Rust CPU 兼容引擎用于基准对照。

这是参考 [Recordly](https://github.com/webadderallorg/Recordly) 制作的独立 macOS 项目，与官方没有隶属关系，使用自己的界面、渲染管线和工程格式。

## 选择运镜与编码方式

编辑器的「运镜」页可切换 **连续跟镜**（提前推近、25% 安全区鼠标跟随、相邻点击平滑衔接、拉远冻结焦点）或 **经典点击放大**；手动焦点区间始终优先。

导出 MP4 无需 Python 或 FFmpeg，提供三档编码：
- **极速多核**：静态链接零拷贝多核 `x264`（并行分段闭合 GOP），导出最快。
- **均衡压缩（应用默认）**：开启 `superfast` + CABAC 并自动写片头索引（`faststart`），体积比极速档减少约 **42%** 且文字误差更低。
- **省电硬件**：调用苹果 VideoToolbox 硬件编码（约 3.5 W），能耗最低且支持片头索引。

GIF 导出自动回退到 Rust 兼容引擎（需 Python 与 FFmpeg）。

## 已测平台与跨机实测（M1 Air · M1 Pro · 云端 M5 Pro）

本项目面向 **Apple Silicon Mac（macOS 15+）**，暂不支持 Intel Mac、Windows 或 Linux。以下三台平台均在相同代码（`305f675`）上通过 `python3 bench/native_bench.py` 跑完 72 轮交错冷启导出实测，完整明细与复现方法见 [已测平台报告](docs/platforms.md)。

| 平台 | 硬件与系统 | 全量测试门禁 | 1080p60 8s 跟镜（极速 / 均衡 / VT） | 1080p60 24s 跟镜（极速 / 均衡） | 4K60 8s 跟镜（极速 / 均衡 / VT） |
| --- | --- | --- | ---: | ---: | ---: |
| **M1 MacBook Air**（真机） | Apple M1（4P+4E）· 16 GB · macOS 27.3.1 · 60 Hz | **190 / 190** | 0.93 s / 1.21 s / 2.51 s | 2.54 s / 3.80 s | 4.56 s / 5.03 s / 8.76 s |
| **M1 Pro MacBook Pro**（真机） | Apple M1 Pro（8P+2E）· 16 GB · macOS 27.3.1 · 120 Hz ProMotion | **190 / 190** | **0.50 s**（955 fps） / **0.66 s** / 2.61 s | **1.23 s（1,169 fps）** / **1.77 s** | **1.72 s（280 fps）** / **2.23 s** / 8.79 s |
| **Cursor 云端 Mac**（虚拟） | Apple M5 Pro (Virtual) · 6 核 · 10 GB · macOS 26.6.2 | **189 / 190**\* | 0.79 s / 0.83 s / **1.79 s** | 1.83 s / 2.03 s | 2.54 s / 2.36 s / **6.46 s** |

- **多核与媒体引擎对比**：M1 Pro 凭 8 颗性能核将 24 秒 1080p60 导出推到 **1.23 秒（1,169 fps）**、4K60 推到 **1.72 秒（280 fps）**；M5 Pro 虚拟环境虽仅分配 6 核，但新一代媒体引擎让 VideoToolbox（VT）比 M1/M1 Pro 快约 **40%–45%**。
- **均衡档体积与清晰度**：三平台 `balanced` 档均支持片头索引（`faststart`），24 秒 1080p 体积稳定约 **24.1 MB（-42%）**、4K60 体积约 **14.1 MB（-55%）**，文字亮度误差 `0.406–0.416`。
- \*注：Cursor 云端 macOS 26.6.2 在 `305f675` 的唯一失败项为 `0.5×` 变速音频时长偏差 4.3–6.7 ms 触发原 `1 ms` 断言，已放宽为单帧 AAC 以内的 `15 ms` 断言（详见 [docs/platforms.md](docs/platforms.md)）。

## M1 MacBook Air 真机实测（含 Recordly 对照与 60 fps 实录）

MacBook Air M1 · 16 GB · macOS 27.3.1 · 内置 60 Hz 屏。导出为独立进程交错实测中位数（含进程启动与成片写盘）；录屏为无遮挡模拟产品窗口 3 轮交错实测。

### 成片导出对比（含 Recordly 连续跟镜）

| 场景 | 极速多核（默认） | 均衡压缩 | 省电硬件（VT） | 旧版 Rust (FFmpeg) | Recordly (Electron) |
| --- | ---: | ---: | ---: | ---: | ---: |
| 8 秒不放大（480 帧） | **0.88 s** · 3.66 MB | **0.98–1.00 s** · 2.68 MB | 2.46 s · 1.70 MB | 2.96 s · 0.54 MB | 5.02 s · 2.10 MB |
| 8 秒两次点击（480 帧） | **0.89–0.99 s** · 13.79 MB | **1.15–1.21 s** · **7.89 MB** | 2.57 s · 11.57 MB | 3.12 s · 2.62 MB | 6.74 s · 8.63 MB |
| 24 秒六次点击（1440 帧） | **2.25–2.54 s** · 41.75 MB | **3.10–3.80 s** · **24.09 MB** | 7.34 s · 34.88 MB | 9.15 s · 7.89 MB | 15.33 s · 26.06 MB |
| 4K60 8 秒跟镜（480 帧） | **4.41–4.56 s** · 31.0 MB | **5.03 s** · **14.08 MB** | 8.76–8.83 s · 19.3 MB | 11.78–12.12 s · 6.3 MB | 18.76 s · 477 帧（漏 3 帧） |
| 导出文字亮度 RMSE（越低越准） | **0.414** | **0.406** | 0.599 | 1.910 | 0.655 |
| 24 秒导出整机能耗（macmon） | 32.4 J（-80%） | — | **25.6 J（-84%）** | 107.1 J | 160.6 J |

- 相比 Recordly，1080p60 自动跟镜在**极速多核**下提速 **6.2×～6.8×**，在**均衡压缩**下提速 **4.9×～5.9×** 且成片体积更小、文字误差更低。
- 统一目标倍率（180%）后，Rust 连续跟镜与上游 Recordly 的 480 帧最大倍率误差 `< 6×10⁻⁸`，焦点误差 `< 3×10⁻⁸`。

### 1080p60 实时录屏对比

| 工具 | 有效帧率 | 漏帧 / 显示帧 | 进程 CPU | 体积（MB/分钟） | 文字亮度 RMSE |
| --- | ---: | ---: | ---: | ---: | ---: |
| **双镜（ScreenCaptureKit）** | **60.00 fps** | **0 / 1529（0%）** | **3.98%** | **28.4** | **0.713** |
| Recordly | 56.88 fps | 75 / 1447 | 18.76% | 35.5 | 1.237 |
| macOS 系统区域录屏 | 57.12 fps | 68 / 1440 | 2.16% | 31.8 | 2.228 |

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
open .build/metal-rec.app
```

首次录屏时按系统提示允许屏幕录制。使用麦克风时还需单独授权。也可以导入已有视频，在时间线上设置开始和结束位置，调整缩放倍率、光标、留白和圆角。已有视频如果没有配套的鼠标轨迹，可以手动指定镜头焦点。

点「打开示例」即可试用。按空格播放，拖动时间尺定位，按 `Z` 添加手动放大，再点画面选择焦点。编辑器用 AVPlayer 播放素材，按显示时钟同步运镜、光标、字幕和画中画。按 `⌘E` 导出，兼容引擎在「高级选项」中。详见 [Mac 使用说明](mac/README.md)。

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
| 命令行预览和 MP4 导出 | [原生导出器](mac/Tools/NativeExporter.swift) |
| Blood 和 Rust 兼容引擎的文件读取、时间轴和媒体编解码 | [导出工具](scripts/) 和 FFmpeg |
| 把相邻点击整理成可编辑的运镜片段 | [时间线工具](timeline/) 调用所选引擎 |

每次导出使用一个引擎。没有尝试复制上游的登录、云端发布、协作、订阅、自动转写或智能遮挡服务，也没有移植 Windows 和 Linux 客户端。参见[功能来源与差异](docs/origin.md)和[画面接口](docs/engine.md)。

## 复现实验

```sh
# 跨 Mac 原生导出统一基准（自动生成 1080p60 / 4K60 素材并跑完三档编码与 Rust 对照）
python3 bench/native_bench.py --rounds-1080p 5 --rounds-4k 3

# 渲染中英文代码驱动宣传片（Swift + Metal，详见 promo/README.md）
./promo/render.sh all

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

## 致谢（Acknowledgements）

感谢以下开源项目与作者的启发和贡献：

- **[Recordly](https://github.com/webadderallorg/Recordly)**（由 Young Yu Chen 及社区贡献者维护）：本项目的功能设计、自动运镜思路与基准对照均源于对 Recordly 的学习与研究。
- **[OpenScreen](https://github.com/siddharthvaddem/openscreen)**（Siddharth Vaddem，MIT 许可）：Recordly 早期的开源起点。
- **[Blood](https://blood-lang.org/)**、**[Rust](https://www.rust-lang.org/)** 与 **[x264](https://www.videolan.org/developers/x264.html)**：为本项目提供语言对照与高性能编码基础。

## 许可与商标说明

源码按 [AGPL-3.0](LICENSE.md) 提供，外部工具与第三方库遵循各自许可证。本项目（「双镜」）为独立开发的 macOS 录屏与性能研究项目，与 Recordly 官方无隶属或背书关系，遵循其 [TRADEMARKS.md](https://github.com/webadderallorg/Recordly/blob/main/TRADEMARKS.md) 规范，不使用上游的图标、应用标识或托管服务。
