# 双镜 macOS 应用

原生 SwiftUI 应用，面向 macOS 15（Apple 芯片）。它负责录屏、工程编辑和调用已有的 `scripts/studio.py`，不自己做像素渲染。

## 构建

在仓库根目录执行：

```sh
bash mac/build.sh          # 生成 .build/双镜.app，并编译运行 .build/mac-tests
bash mac/build.sh app      # 只组装应用
bash mac/build.sh test     # 只跑不启动界面的自检
```

云端或没有图形会话时也可以编译。脚本只调用 `swiftc`、`iconutil` 和 `plutil`，不会打开应用、申请录屏或麦克风权限，也不会改系统设置。

本地若要把指定目录里的 `ffmpeg` / `ffprobe` 打进应用，并让自检能找到它们：

```sh
export DUOJING_MEDIA_BIN="$PWD/.build/local-bin"
export PATH="$PWD/.build/local-bin:$PATH"
bash mac/build.sh
```

`DUOJING_DEBUG=1` 关闭优化。应用运行时若找不到内置脚本，会回退到 `.build/双镜.app` 所在仓库，或 `SHUANGJING_ROOT`。

## 能做什么

- 录制整块显示器、单个窗口或拖拽框选的区域，采集系统声音，可选麦克风。
- 以 120Hz 轮询光标位置和按键，写成 `time_ms,x,y,click` 轨迹，不需要辅助功能权限。
- 打开视频或 `.duojing` / `.json` 工程，预览、裁切、变速。
- 调整缩放、留白、圆角、渐变背景、光标平滑、自动缩放、手动焦点、字幕和摄像头画中画。
- 保存工程时，工程目录内的素材写相对路径。
- 导出 MP4 或 GIF，引擎在 Blood 与 Rust 之间选择。界面把绝对路径工程交给 `python3 scripts/studio.py`，成功后再原子替换目标文件。

## 限制

- 预览是所选引擎的单帧 PNG，不是实时播放原片。播放只是按工程帧率推动时间并刷新预览，素材很长时会受 Python 与引擎启动开销影响。
- 录屏依赖 macOS 15 的 ScreenCaptureKit（`SCRecordingOutput`）。首次使用要在系统设置里允许屏幕录制；开麦克风时还要允许麦克风。本构建脚本不会去触发这些权限。
- 光标轨迹是轮询得到的，不是系统事件流，极快的点击可能并到相邻采样。窗口被拖动时位置大约每 0.25 秒更新一次。
- 字幕、画中画、混音和 GIF 是否可用，取决于 `scripts/studio.py` 与本机 ffmpeg。应用只负责把字段传过去。
- 界面里的运镜曲线只用于理解当前参数，成片以引擎输出为准。
- 应用做了临时 ad-hoc 签名。没有开发者证书时，系统对录屏权限的识别可能要在签名变化后重新授权。
