# metal-rec 双语发布短片 V3

在支持 Metal 的 Mac 上，从仓库根目录运行 `./promo/render.sh all`。脚本编译一次，生成一条原创配乐，输出中文、英文两支 58 秒短片并分别验收。单独渲染可以用 `./promo/render.sh zh` 或 `./promo/render.sh en`。需要 Swift 编译器、Python 3、带 libx264 和 ebur128 的 FFmpeg 及 ffprobe。

## 八幕分镜

| 片中时间 | 内容 |
| --- | --- |
| 0–5 秒 | 钛金属快门、片名和产品定位 |
| 5–12 秒 | 菜单栏示意、真实悬浮条和窗口缩略图选源 |
| 12–23 秒 | 三轨工作台、运镜检查器，15.5 秒切入连续 450 帧自动跟镜实录 |
| 23–29 秒 | 60 帧实录、三组掉帧时间线和 CPU 占用 |
| 29–39 秒 | M1 Air 导出竞速和能耗对照，35 秒进入三平台实测 |
| 39–47 秒 | 三档导出、均衡压缩体积与静态代码放大镜 |
| 47–52 秒 | Swift 录制、统一内存、Metal 合成和编码流水线 |
| 52–58 秒 | 四张各 45 帧的回顾卡，最后 3 秒显示仓库地址和许可证 |

## 素材与复现

素材只读，不进 Git。脚本以共享 Git 目录的父目录为基准寻找主工作区的 `.build`，在独立工作树中也能使用。可分别设置以下两个环境变量。

| 目录 | 所需文件 |
| --- | --- |
| `PROMO_UI`，默认 `.build/ui-shots` | `05_floating_launch_bar.png` 为 1164 × 104，`01_capture_hud.png`、`02_editor_overview.png`、`03_editor_zoom_tab.png` 和 `04_export_sheet.png` 均为 2560 × 1600 |
| `PROMO_MEDIA`，默认 `.build/opt10x` | `recordly_vs_metal_short.mp4`、`camera_short.json`、`live_sample.mp4`、`record_results.json`、`frames/code_2x.png` |

两版保留实拍界面的原始中文，独立排版片名、卖点、标注和数据。选源与剪辑窗口按原比例推移，标注线止于边框。跟镜取对比视频下半幅 1920 × 1080 的第 0–449 帧，倍率逐帧读取。点击在源帧 84、216，对应成片第 1014、1146 帧，帧号从零开始。

`Timeline.swift` 统一驱动 120 BPM 的 116 拍、3480 帧画面和 48 kHz 立体声配乐。每帧对应每声道 800 个采样点。`Plates.swift` 逐字形检查华文宋体、苹方、Bodoni 72、Helvetica Neue 和 Menlo，遇到缺字或字体回退即中止。`FilmPost.metal` 在真实界面和跟镜视频区域保留原色，在外部合成双尺度光晕、快门与液面倒影。

## 数据口径

- [三平台报告](../docs/platforms.md) 的主表使用同一提交 `305f675` 的交错冷启动中位数。每台 72 轮，共 216 轮。两列分别是 24 秒 1080p60 和 8 秒 4K60 的自动跟镜导出。M1 Pro 另有 8 秒 1080p60 成绩 0.50 秒、955 fps。M5 Pro 为 Cursor 云端虚拟机，282 fps 是 24 秒 1080p60 的 VideoToolbox 硬编成绩。
- M1 Air 的蓝色小字来自 `.build/native-bench/m1_air_v021_check.json` 的独立复测，未计入上述 216 轮。24 秒 1080p60 复测汇总为 2.365 秒、608.9 fps，8 秒 4K60 为 4.254 秒、112.8 fps。两次测试的 4K 均衡档分别为 5.03 秒和 4.87 秒。
- [M1 Air 对照](../README.md) 中，6.8 倍来自 8 秒自动跟镜多核 x264 和 Recordly 的同轮对比（0.986 秒与 6.739 秒）。三平台基准中 M1 Air 的同类任务为 0.926 秒，后续独立复测为 1.123 秒，这两批没有配对的 Recordly 测试。能耗降低 84% 来自 24 秒 VideoToolbox 和 Recordly 的对比。录屏掉帧数为三轮合计，滚动时间线取各工具第一轮的实际缺帧位置。
- 体积方阵分别以相同分辨率下的极速多核档为基准。均衡档的 24.1 MB 和 14.1 MB 分别节省约 42% 和 55%。Recordly 的 26.1 MB 只对应 24 秒 1080p。静态代码的 0.406 是均衡档亮度 RMSE，右侧放大镜展示多核 x264 的真实裁切。
- 末幕前的两项是独立阶段计时。Metal 合成取 `opt10x/round1/summary.json` 的 1440 帧与 556.78 毫秒，约 2586 帧/秒。Rust 运镜规划取 `opt10x/summary.json` 的 8 秒跟镜样本，约 0.82 毫秒。

## 复查成片

成片和报告都在当前工作树的 `.build/promo/`。每种语言分别输出 `metal-rec-launch-{zh,en}.mp4`、`contact_sheet_{zh,en}.png`、`stills_{zh,en}/scene_01.png` 至 `scene_08.png` 和 `checks_{zh,en}.json`。24 格分镜覆盖五张真实界面、两次跟镜、三机实测和四张回顾卡。

运行 `python3 promo/verify.py all` 可重新完整解码、检查轨道并抽帧。检查包括 H.264 High、1920 × 1080、60/1 fps、逐帧等间隔时间戳、BT.709、片头索引、音画起止一致、AAC 立体声、−14 LUFS（容差 0.1 LU）和低于 −1.0 dBTP 的真峰值。单独调用时若需依赖项目的 FFmpeg 包装脚本，先将主工作区的 `.build/local-bin` 加入 `PATH`。
