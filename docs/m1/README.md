# M1 MacBook Air 本机实测

2026 年 12 月 29 日，MacBookAir10,1，Apple M1，16 GB 统一内存，macOS 27.3.1，接电，低电量模式关闭。Blood 0.0.26、Rust 1.101.0、Python 3.9.6、FFmpeg 9.1。使用本机现有的 x265 动态库路径启动 FFmpeg，未改系统环境。普通导出使用 libx264 veryfast、CRF 18、yuv420p。

## 哪个引擎更快

在[优化前同一版本](https://github.com/aa2246740/blood-recordly/commit/c6f23bfbe7b34886dd3bf5fb2d4a0724ee10e45a)连续跑三组完整基准。每组先预热，再轮换两种引擎的执行顺序。表中将三组的原始轮次合并后取中位数。渲染每轮 90 帧，先用每轮总耗时除以 90，和云端报告直接取所有单帧中位数的算法略有区别。耗时降幅以较慢者为分母。

| 任务 | Blood | Rust | 各轮领先次数 | 耗时差距 |
|---|---:|---:|---|---|
| 1080p 渲染 | 0.515 毫秒/帧 | 0.365 毫秒/帧 | Rust 30/30 | Rust 少用 29.2% |
| 4K 渲染 | 2.607 毫秒/帧 | 2.027 毫秒/帧 | Rust 24/24 | Rust 少用 22.3% |
| 1 万次点击规划 | 27.43 微秒 | 33.76 微秒 | Blood 30/30 | Blood 少用 18.8% |
| 1080p 3 秒含音频 MP4 导出 | 975.5 毫秒 | 970.5 毫秒 | Blood 10/18，Rust 8/18 | 差 0.5%，无稳定赢家 |

[原始轮次和工具链](runs.json)包含三次正式运行。每组通过 17 项正确性测试，覆盖 127 帧、85,768,718 个像素。两版成片解码后 90 帧和音频相同。3 秒导出还包括启动命令、读写素材、转换像素格式、混音和编码。渲染本身的优势只占总时长的一小部分。

另取 [Recordly 原版函数](../../baseline/)进行 3 组共 21 轮对照。只测整理好的点击列表到 3,996 个镜头片段的分组和排期，原版、Blood、Rust 中位用时为 1,767.13、26.17、32.66 微秒，逐段输出一致。按此口径 Blood 和 Rust 分别是原函数的 67.5 倍和 54.1 倍。这里的原生批次规模和上表的独立运镜测试不同。未测原应用的全流程录制或导出，不能推断相对于原应用的整机提速。

## 普通导出实际省了多久

改用 1 MiB 缓冲区的本地 Unix 套接字传送视频帧，导出多帧视频时由后台线程提前画字幕。没有降低分辨率、帧率、码率要求或编码质量。每一项都在相同的两份引擎动态库下轮换新旧脚本，完整预热一遍后计时六轮。每一对的 MP4 文件都逐字节相同。24 对都由新版领先。

| 素材与引擎 | 优化前 | 优化后 | 用时减少 |
|---|---:|---:|---:|
| 3 秒 1080p，有音频，Blood | 1.098 秒 | 0.900 秒 | 18.0% |
| 3 秒 1080p，有音频，Rust | 1.052 秒 | 0.908 秒 | 13.7% |
| 8 秒 720p，有字幕和画中画，Blood | 1.753 秒 | 1.199 秒 | 31.6% |
| 8 秒 720p，有字幕和画中画，Rust | 1.841 秒 | 1.250 秒 | 32.1% |

[逐轮数据与输出摘要](standard.json)中每行是一个独立测试组，用同一引擎比较新旧版本。不同组在不同时段运行，机器负载有波动。比较两种语言时请看直接交替执行的测试。

在[优化后的提交](https://github.com/aa2246740/blood-recordly/commit/80bcc9e8123653124d11d90ee5c445e15abc5f86)上，又单独交替导出同一段 3 秒 1080p 含音频视频 [12 轮](optimized.json)。Blood 用时中位数 0.866 秒，Rust 0.882 秒，差 1.8%。按每轮先后，Blood 赢了 5 轮，Rust 赢了 7 轮。两者差距小于轮间波动。音频和视频解码后与旧版相同。

本机还通过了 79 项应用自检、14 项 Blood、11 项 Rust、42 项时间线和 15 项媒体测试。解压本机包后，用包内脚本、动态库和本机 Python 3.14.3 实际导出，普通示例与旧版相同，开启抠像的 Blood 成片与 Rust 成片逐字节相同。

另测同一段 1080p 视频，固定新版 Rust 和像素格式，libx264 用时 0.903 秒，VideoToolbox 硬编码用时 0.911 秒。后者使用 h264_videotoolbox、allow_sw=0、q:v=65。它只在六轮里赢了两轮，且两种有损编码的质量参数、文件大小和图像并不等价。没有更换默认编码器。[VideoToolbox](https://developer.apple.com/documentation/videotoolbox/kvtvideoencoderspecification_requirehardwareacceleratedvideoencoder) 和 ANE 分别测试。

## ANE 能帮上哪一步

新增的「去掉画中画背景（ANE）」默认关闭。应用用 [Apple Vision 人物分割](https://developer.apple.com/documentation/Vision/applying-matte-effects-to-people-in-images-and-video)生成半透明遮罩，再交给所选引擎叠加。工程有画中画时才显示选项。要求系统列出的[可用计算设备](https://developer.apple.com/documentation/vision/vnrequest/supportedcomputestagedevices)包含 ANE，再[为主阶段指定设备](https://developer.apple.com/documentation/vision/vnrequest/setcomputedevice(_:for:))。普通缩放、圆角、混音和 H.264 编码不经过这条路径。

### 同一段真人抠像视频

用 8 秒桌面示例，替换为公开的真人小窗视频，使用 Rust 引擎。1280×720、30 fps、240 帧，含运镜、三段中文字幕和 280×158 画中画。使用 Vision 的 balanced 质量档。每种设备先完整预热一次，随后四轮循环换位，每次启动新进程，包含解码、抠像、合成、编码和写盘。每次检查帧数和音轨。

| Vision 主阶段 | 完整导出中位数 | 相对指定 CPU 的速度 |
|---|---:|---:|
| CPU | 23.37 秒 | 1.00 倍 |
| GPU | 13.85 秒 | 1.69 倍 |
| 自动 | 4.58 秒 | 5.11 倍 |
| ANE | 4.52 秒 | 5.17 倍 |

[四轮计时](ane-export.json)中，指定 ANE 比指定 CPU 少用 80.7% 的时间。系统自动选择只比指定 ANE 多用约 57 毫秒，二者很接近。这里比较的是同一效果的设备配置，没有测量硬件占用率，也没有把自动模式的实际硬件归属当成已知。普通导出省去了抠像步骤，会更快。

[全部 240 帧的遮罩对照](masks.json)中，每帧都包含前景和背景。在 0 到 255 的透明度中以 128 为界，CPU 与 ANE 人物区域交并比的中位数为 99.986%，最低 99.911%。这是两种设备结果的一致性，不能代替人工标注的准确率。视频只有一人、光线清晰，发丝、遮挡、快速动作都需要另测。卡通示例中出现过整个人物被当成背景的情况。另有一张纯色测试帧被识别出前景，不能依靠抠像来遮挡敏感内容。此功能默认关闭。

### 屏幕文字识别

另用[原始演示图](../demo-input.png)做 [Vision 文字识别测试](../../bench/vision_ocr.swift)。准确模式，简体中文和英语，不开语言纠错。主阶段各配置预热后轮换 16 轮，按整次识别请求计时。四种设置均返回相同的 65 行文本。自动、CPU、GPU 和 ANE 耗时中位数分别是 309.7、309.8、313.4 和 314.4 毫秒。[这次实测](ocr.json)没有发现手动指定 ANE 能提速，应用没有加入这一步。

## 复现

需要 macOS 15 或更高版本、Apple 芯片、Xcode 命令行工具、Python 3.9 以上及可运行的 FFmpeg 和 ffprobe。在仓库根目录运行。对照脚本会通过 git show 读取历史脚本，需要保留上述提交的历史记录。基准只在本机读写文件，不会启动摄像头、麦克风或录屏。

```sh
make setup
make app
make test
make bench
python3 bench/zoom_bench.py
python3 baseline/run.py
python3 bench/mac_export.py
python3 bench/run.py --only e2e --rounds-e2e 12
swiftc -O -target arm64-apple-macos15.0 bench/vision_ocr.swift -o .build/vision-ocr
.build/vision-ocr
```

前面的 make bench 会生成 1080p 对照素材，make test 会生成 720p 桌面示例。若想复现最初的三组引擎数据，在上述旧版分别运行三次 make bench、运镜和原版对照命令，每一组都单独保存 .build 中的三份摘要。当前版的渲染引擎和运镜实现未变，导出脚本已更新。

抠像测试额外使用 [Antoni Shkraba 的真人视频](https://www.pexels.com/video/man-looking-at-the-camera-while-talking-8048247/)，不随仓库分发。测试文件为 1280×720、50 fps、无音轨。核对文件摘要后运行下列命令，也可以换成本机其他有真人出镜的素材，数值会随输入变化。

```sh
curl -fL 'https://videos.pexels.com/video-files/8048247/8048247-hd_1280_720_50fps.mp4' -o .build/8048247.mp4
shasum -a 256 .build/8048247.mp4
python3 bench/mac_export.py --webcam .build/8048247.mp4
python3 bench/mac_export.py --webcam .build/8048247.mp4 --masks
```
