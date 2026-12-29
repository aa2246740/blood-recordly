# 关于双镜

双镜是独立实现的 macOS 录屏编辑器。仓库名中的 Recordly 用来标明研究对象。项目与原作者没有隶属或代言关系，不使用上游的图标、应用身份、预编译程序、示例录屏或托管服务。

功能参考来自 Young Yu Chen 和贡献者维护的 [Recordly](https://github.com/webadderallorg/Recordly/tree/371804f9f50fb5f469c463f513426c36a3a0ee38)。上游快照固定在 2026 年 12 月 29 日读取的 `371804f`。本仓库以 [GNU AGPL v3](../LICENSE.md) 提供源代码，另见上游[品牌说明](https://github.com/webadderallorg/Recordly/blob/371804f9f50fb5f469c463f513426c36a3a0ee38/TRADEMARKS.md)。

## 两版实现对应上游哪些环节

| 原工作流 | 双镜的实现与差异 |
| --- | --- |
| [屏幕录制](https://github.com/webadderallorg/Recordly/blob/371804f9f50fb5f469c463f513426c36a3a0ee38/electron/native/ScreenCaptureKitRecorder.swift) | 共用 macOS 采集接口，把视频与鼠标轨迹分开保存。 |
| [寻找交互点](https://github.com/webadderallorg/Recordly/blob/371804f9f50fb5f469c463f513426c36a3a0ee38/src/components/video-editor/timeline/zoomSuggestionUtils.ts) | 引擎根据点击时刻和坐标运镜，也支持时间段内手动指定焦点。可通过[时间线工具](../timeline/)把相邻点击分组，避开已有手动区间并保留提前量。 |
| [绘制光标](https://github.com/webadderallorg/Recordly/blob/371804f9f50fb5f469c463f513426c36a3a0ee38/src/components/video-editor/videoPlayback/canvasCursorRenderer.ts) | 两版分别计算平滑轨迹和点击波纹，按运镜后的坐标绘制恒定大小的圆形光标。 |
| [视频合成](https://github.com/webadderallorg/Recordly/blob/371804f9f50fb5f469c463f513426c36a3a0ee38/src/lib/exporter/modernFrameRenderer.ts) | 两版分别实现 CPU 单线程取景、采样、渐变、留白和圆角。统一用整数运算和最近邻采样，便于逐像素比较，放大时文字边缘会有锯齿。 |
| [渲染与导出](https://github.com/webadderallorg/Recordly/blob/371804f9f50fb5f469c463f513426c36a3a0ee38/src/lib/exporter/modernVideoExporter.ts) | 共享 FFmpeg 读写媒体。整段导出包含解码、传帧和编码开销，不能从单帧吞吐量直接推算。 |

双镜的项目格式独立于上游。[时间线基准](../baseline/)直接计时原版处理已整理点击的分组和排期代码。画面与导出测试只比较两份独立实现处理相同素材时的速度。没有计时上游 Electron 或 Metal 程序，结果也无法衡量屏幕捕获丢帧、交互延迟或不同语言的一般性能。
