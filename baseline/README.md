# 从点击生成运镜建议，和原版 Recordly 比一次

**倍数只表示同一批已整理好的点击生成运镜片段的速度。** 这里没有运行 Electron，也没有测录屏、预览、视频渲染和导出。不能据此说整款应用快了多少，或把差异全部归给编程语言。

## 运行

在同一台 Apple 芯片 Mac 上，从仓库根目录执行。需要项目工具链、Xcode 命令行工具、Python 3.9+ 和 Node.js 22.13+（本地用 22.22.2）。缺少 Node 时可用 `brew install node`。无需 npm 包或拉取上游仓库。

```sh
make engines
python3 baseline/run.py --quick
python3 baseline/run.py
```

快速模式只用 128 次点击、3 个手动区间、3 轮，检查能否跑通，不输出倍数。正式模式复用 [现有基准](../bench/zoom_bench.py) 的 10,000 次点击、60 个手动区间和 86,400,000 毫秒时间轴。这是确定性合成数据，点击集中在前段，只有部分手动区间会影响结果。

成功时标准输出和 `.build/baseline-summary.json` 是同一行 JSON。先跑边界样例，再核对正式输入。每批检查每次返回的片段数，并在计时后逐段核对该批最后一次输出的起点、终点和两个焦点坐标。四种调用都须与原生接口的独立参考结果完全相同。出现差异时以非零状态退出，清除旧摘要，不报倍数。

## 怎么读结果

| 摘要字段 | 实际计时的工作 |
| --- | --- |
| `entry` | Node 调用原版 `buildInteractionZoomSuggestions`。包含遥测规范化、按键配对、轨迹和停留分析、筛选显式点击及后续全部分组与排期。单列耗时，不用于计算倍数。 |
| `prepared` | Node 从同一原函数第 239 行开始。候选点击由原版预先生成。保留原来的排序、分组、保留区间查找、前后镜头约束、倒序延迟及结果对象分配。 |
| `blood`、`rust` | 直接调用两份发布库的 `suggest_zooms`，包含原生输入校验和结果写入，复用调用方提供的输出缓冲区。 |

三方使用同一条无裁剪、无变速的时间线。原版省略 `clipRegions`，按单段处理。每个事件都是 `click`，不带 `mouseButton` 或释放事件。程序核对原版提取的每次点击与输入同一时刻、同一焦点、按下即结束，且强度彼此相等。焦点按原生接口的百万分之一精度还原为整数，时间用整数毫秒，手动区间左闭右开。

**切入、切出以及末次点击后的停留均固定为 250 毫秒。** 原版的动画预设会额外计算弹簧稳定时间，仅把配置设为 250 毫秒无法得到同一排期。这里在两个 Node 入口统一提供固定的 `getZoomPresentationTiming` 返回值，排除动画曲线求解。没有删去原版的点击分析来冒充完整入口，也没有拿包含分析的总耗时除以原生耗时。

正式模式在预检和一批预热后测 7 轮，每轮轮换起始顺序。每批调用次数分别为 2、16、500、500，让快慢不同的实现都能批量计时。Node 在进程内使用 `process.hrtime.bigint()`，[原生计时循环](batch.c) 用 `CLOCK_UPTIME_RAW`。计时不含进程启动、编译、跨进程传参、Python 与 C 参数转换、输入准备和输出比对。包含调用循环、返回数量检查及计时期间发生的内存管理。

- 单次中位耗时为 `median(batch_ns[名称]) / calls_per_round[名称]`，单位为纳秒，摘要中记为 `median_ns`。
- `speedup_vs_prepared` 为 `prepared` 的单次中位耗时除以对应原生库的单次中位耗时。耗时减少百分比可按 `(1 - 1 / 倍数) × 100%` 计算。
- `checksum` 是按顺序将所有片段的起止时间、横纵坐标写成小端无符号 32 位整数后所得 SHA-256 的前 16 位。摘要也记录了机器、Node 版本和两份库的短摘要。

## 上游快照和生成方式

[Recordly 固定版本](https://github.com/webadderallorg/Recordly/tree/371804f9f50fb5f469c463f513426c36a3a0ee38/src/components/video-editor) 由 Young Yu Chen 和贡献者维护。随附的 [三份 TypeScript 源码](upstream/) 逐字保留，按仓库根目录的 [GNU AGPL v3](../LICENSE.md) 提供，另保留上游的 [OpenScreen 声明](upstream/NOTICE.md)。

[运行适配代码](recordly.mjs) 每次先校验三个文件的 SHA-256，去掉模块导入及重复导出，拼接原函数和固定时长适配器，再用 Node 内置的 `stripTypeScriptTypes` 生成 `.build/baseline-recordly.mjs`。原版公开函数的函数体原样保留。新增的 `fromCandidates` 入口直接使用 [原文件第 239 行至末尾](https://github.com/webadderallorg/Recordly/blob/371804f9f50fb5f469c463f513426c36a3a0ee38/src/components/video-editor/timeline/zoomSuggestionUtils.ts#L239-L349)，没有另写分组算法。多片段映射用到的两个源时间辅助函数未打包，生成文件仅供本基准的单段路径使用。

如已有上游 Git 仓库，可按下面的路径逐字核对快照。将第一行换成实际路径即可。

```sh
repo=../Recordly
rev=371804f9f50fb5f469c463f513426c36a3a0ee38
for f in timeline/zoomSuggestionUtils.ts timeline/cursorInteractionCandidates.ts videoPlayback/cursorPress.ts; do
  git -C "$repo" show "${rev}:src/components/video-editor/$f" | cmp - "baseline/upstream/${f##*/}" || exit 1
done
```
