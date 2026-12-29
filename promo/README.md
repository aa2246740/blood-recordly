# metal-rec 双语发布短片

在支持 Metal 的 Mac 上，从仓库根目录运行。需要 Swift 编译器、Python 3、带 libx264 和 ebur128 的 FFmpeg 及 ffprobe。字体用华文宋体、苹方、Bodoni 72、Helvetica Neue 和 Menlo。

| 命令 | 结果 |
| --- | --- |
| `./promo/render.sh` 或 `./promo/render.sh all` | 编译一次，共用同一条配乐，输出中英两版并分别验收 |
| `./promo/render.sh zh` | 仅渲染中文版 |
| `./promo/render.sh en` | 仅渲染英文版 |

两版各 56 秒。片头直接说明产品用途，11.5 秒进入实拍跟镜演示，之后依次展示录屏流畅度、导出速度、视频体积和文字清晰度。英文版保留实际录屏里原有的中文示例窗口。

## 素材

默认从主工作区的 `.build/opt10x` 只读加载素材。素材不进 Git，在另一台机器上复现时可设置 `PROMO_MEDIA` 指向包含以下文件的目录。

| 文件 | 用途 |
| --- | --- |
| `live_sample.mp4` | 第四幕实录小窗，按解码顺序逐帧读取 |
| `record_results.json` | 三条帧时间线使用各自第一轮编号窗口的真实缺帧位置，数字为三轮汇总 |
| `frames/code_2x.png` | 第六幕放大镜取下半幅多核导出样本，左侧单列均衡档文字误差 |
| `recordly_vs_metal_short.mp4` | 第三幕截取下半幅 1920 × 1080，从成片第 750 帧起连续播放全部 480 帧，前后各保留一秒首尾帧 |
| `camera_short.json` | 跟镜倍率逐帧读数，点击发生在源视频第 84 和 216 帧，从零开始计数 |

发布片引用 M1 MacBook Air 的实测结果。导出竞速使用同一加速时钟。6.8 倍对应 8 秒自动跟镜多核 x264，580 FPS 对应 24 秒自动跟镜多核 x264。节能 84% 对应 24 秒 VideoToolbox 和 Recordly 的对比。体积方阵每格代表 0.2 MB。

## 制作与验收

- `Timeline.swift` 定义共用时钟。120 BPM 的 112 拍对应 3,360 帧，每帧对应 800 个立体声采样点。
- `Film.swift` 调度八幕，`Plates.swift` 用 CoreText 测量字形边界。中文等比缩放，遇到缺字或字体回退会停止渲染。`Renderer.swift` 把画布交给 `FilmPost.metal`，完成双半径高斯光晕、快门、扫描和倒影。
- `AudioSynth.swift` 通过固定种子生成原创合成器、鼓组和拟音，输出 48 kHz 双声道浮点 WAV。无需采样包。
- `main.swift` 接收 `frames 素材目录 --lang zh` 或 `--lang en`。可在末尾附上所需的帧号，按从小到大顺序向标准输出写入 BGRA 原始帧。
- 输出都在 `.build/promo/`。成片为 `metal-rec-launch-zh.mp4` 和 `metal-rec-launch-en.mp4`。分镜、剧照及验收报告按语言区分，例如 `contact_sheet_zh.png`、`stills_zh/` 和 `checks_zh.json`。
- 运行 `python3 promo/verify.py all` 可复查两支成片并重新抽帧，参数也可选 `zh` 或 `en`。检查项包括完整解码、轨道时长、帧数、色彩标记、片头索引、响度和真峰值。若 FFmpeg 依赖项目里的包装脚本，先将主工作区的 `.build/local-bin` 加入 `PATH`。
