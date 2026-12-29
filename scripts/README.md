# 导出与预览

`scripts/studio.py` 读取一份工程，把每一帧交给 Blood 或 Rust 引擎绘制，再用 PATH 上的 ffmpeg 封装成片。Python 只做解码、时间轴、混音、画中画和字幕，不自己算缩放和光标。

需要 Python 3.9 或更高版本（只用标准库），以及 PATH 里的 `ffmpeg` 和 `ffprobe`。引擎文件是仓库里的 `.build/blood.dylib` 和 `.build/rust.dylib`。

## 命令

在仓库根目录执行。

```sh
python3 scripts/studio.py export 工程.json 成片.mp4 --engine blood
python3 scripts/studio.py export 工程.json 成片.gif --engine rust
python3 scripts/studio.py preview 工程.json 一帧.png --engine rust --time 1.25
```

`--engine` 只能是 `blood` 或 `rust`。`export` 看输出后缀：`.mp4` 走 H.264，`.gif` 走调色板。`--time` 是源视频上的秒数，必须落在剪辑区间里。已有输出会被原子替换，适合界面写到临时路径再改名。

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
| `autoZoom` | 点击后是否自动推进 | true |
| `audio` | 是否保留并混合全部音轨 | true |
| `manual` | 手动焦点 `[{start,end,x,y}]`，归一化坐标，区间内隐藏光标 | `[]` |
| `captions` | 字幕 `[{start,end,text}]`，时间是源视频秒数 | `[]` |
| `webcam` | 外部摄像头视频，叠在画面右下角 | 省略 |

轨迹 CSV 第一行必须是 `time_ms,x,y,click`。`time_ms` 是从源视频起点计的整数毫秒，不能倒退。`x`、`y` 是左上角为原点的 0 到 1。`click` 为 1 表示这一行是一次点击。没有轨迹时不画光标，手动焦点仍然有效。

示例见 [examples/demo/project.json](../examples/demo/project.json)。

## 画面以外的处理

剪辑、变速和帧率都换算成引擎的输出时间轴，所以点击放大的节奏跟着成片走，而不是跟着源视频的原始速度。预览某一秒时，会先用空帧把引擎状态重放到那一帧，因此点击之后的缩放和平滑与导出同一帧相同。

`audio` 为真时，源里的每条音轨都会裁到剪辑区间、按速度伸缩，再混成一条 48 kHz 立体声。没有音轨就只出画面。GIF 不带声音。

摄像头按成片帧率顺序取样，缩到大约画面宽度的 22%，贴在留白内侧的右下角。素材比成片短时停在最后一帧。

这条管线用的 ffmpeg 没有 `drawtext` 和 `libass`。字幕用 macOS CoreText（`osascript` 调 JXA）按文案各画一次，再叠到底部居中。同文案不会重复画。

MP4 边渲染边送进一个编码进程，不把整段原始像素写到磁盘。GIF 需要先统计调色板，原始帧会写到临时目录，用完即删。

## 测试

```sh
python3 scripts/test_studio.py
```

测试会加载两个真实引擎，并用 ffprobe 检查短片的时长、分辨率、音轨和 GIF。它不跑完整基准。
