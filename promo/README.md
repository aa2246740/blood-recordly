# metal-rec 发布短片

在支持 Metal 的 Mac 上，从仓库根目录运行 `./promo/render.sh`。需要 Swift 编译器、Bodoni 72、Menlo、Python 3，以及带 libx264 和 ebur128 的 FFmpeg 与 ffprobe。脚本会编译工作室程序、合成配乐、逐帧渲染并验收 MP4。

## 素材

默认从主工作区的 `.build/opt10x` 只读加载素材。素材不进 Git，在另一台机器上复现时可设置 `PROMO_MEDIA` 指向包含以下文件的目录。

| 文件 | 用途 |
| --- | --- |
| `live_sample.mp4` | 第四幕实录小窗，按解码顺序逐帧读取 |
| `record_results.json` | 三条帧时间线使用各自第一轮编号窗口的真实缺帧位置，数字为三轮汇总 |
| `frames/code_2x.png` | 第六幕放大镜取下半幅多核导出样本，左侧单列均衡档文字误差 |
| `recordly_vs_metal_short.mp4` | 第七幕仅解码下半幅 1920 × 1080，按原始 60 帧顺序连续播放 |
| `camera_short.json` | 跟镜倍率逐帧读数，点击发生在源视频第 84 和 216 帧，从零开始计数 |

发布片引用 M1 MacBook Air 的实测结果。导出竞速使用同一加速时钟。6.8 倍对应 8 秒自动跟镜多核 x264，580 FPS 对应 24 秒自动跟镜多核 x264。节能 84% 对应 24 秒 VideoToolbox 和 Recordly 的对比。体积方阵每格代表 0.2 MB。

## 制作与验收

- `Timeline.swift` 定义共用时钟。128 BPM 的 90 拍就近取整为 2,531 帧，每帧对应 800 个立体声采样点。
- `Film.swift` 调度八幕，`Plates.swift` 用 CoreText 字形边界排版。`Renderer.swift` 把画布交给 `FilmPost.metal`，完成双半径高斯光晕、快门、扫描和倒影。
- `AudioSynth.swift` 通过固定种子生成原创合成器、鼓组和拟音，输出 48 kHz 双声道浮点 WAV。无需采样包。
- 输出都在 `.build/promo/` 内。`metal-rec-launch.mp4` 为成片，`contact_sheet.png` 和 `stills/` 来自成片解码。`checks.json`、`ffprobe.json`、`audio.log` 和 `timing.log` 保留验收结果与耗时。
- 单独运行 `python3 promo/verify.py` 可复查现有成片并重新抽帧。若本机 FFmpeg 依赖项目里的包装脚本，请先将主工作区的 `.build/local-bin` 加入 `PATH`。
