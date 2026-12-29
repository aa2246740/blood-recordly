# 时间线规划

`timeline/plan.py` 读取工程和点击轨迹，调用 Blood 或 Rust 引擎里的 `suggest_zooms`，把建议写进一份新工程。原工程、原视频和轨迹都不会被修改。

分组、预留区间避让、进入提前量和延迟都在原生库里完成。Python 只负责裁剪和变速的时间换算、路径，以及工程文件的读写。需要 Python 3.9 或更高版本，只用标准库。`end` 为 0 时用 `ffprobe` 读取视频时长。

## 用法

先运行 `make setup` 和 `make engines`，确保命令行能找到 ffprobe。然后从仓库根目录运行所需命令。

```sh
python3 timeline/plan.py 原工程.duojing 新工程.duojing --engine blood
python3 timeline/plan.py 原工程.json 新工程.json --engine rust --trace 另一份轨迹.csv
python3 timeline/plan.py 原工程.json 新工程.json --force
```

`--engine` 选 `blood`（默认）或 `rust`。`--trace` 改用另一份 CSV，不写则用工程里的 `trace`。`--force` 只允许覆盖已经存在的输出文件。输出与原工程、`input`、`trace` 或 `webcam` 是同一个文件时，即使加了 `--force` 也会拒绝。

输出是一份新的 `.duojing` 或 `.json`：

- 建议按原始视频秒数追加到 `manual`，已有手动聚焦原样保留，并按开始时间排序。
- `autoZoom` 设为 `false`，避免自动缩放再套一次。
- 其他字段不动。相对路径会按新工程所在目录重写，绝对路径保持不变。
- 先写入临时文件，再改名替换，避免写出半份文件。

示例（只读，不改 `examples/demo/project.json`）：

```sh
python3 timeline/plan.py examples/demo/project.json .build/edited.duojing --engine blood
```

8 秒演示里两次点击间隔不到 2.5 秒，合成一段 `[0.9, 4.6)`，焦点用第一下点击；原来的 `[5.7, 7.2)` 手动聚焦保留。

## 时间怎么换算

工程里的时间都是原始视频的秒。`end` 为 0 表示到视频结尾，只在工程这一层有这个含义。真正交给引擎的是成片毫秒：

- 只保留 `[start, end)` 里的点击。终点上的点击不算。
- 原始毫秒 `t` 投影为 `floor((t - start) / speed)`，`speed` 取值 0.25 到 4。
- 已有手动聚焦投影成成片上的保留区间，向外取整；重叠或相接的会合并。完全落在裁剪范围外的手动聚焦不参与避让，但仍原样写回。
- 引擎返回的区间再换回原始整数毫秒，向内取整，所以不会碰到旁边的手动聚焦。
- 向内取整后不足 1 毫秒时，只尝试保留点击所在的那一毫秒。它必须完全落在裁剪范围内，并避开所有手动聚焦。放不下时会跳过这条建议，并提示跳过的数量。
- 坐标从 0 到 1 换成 0 到 1000000 的整数，半值向上取整。写回工程时保留 6 位小数。

成片时长必须在 1 毫秒到 24 小时之间。轨迹表头必须是 `time_ms,x,y,click`，时间是不倒退的整数毫秒，坐标在 0 到 1，`click` 只能是 0 或 1。只有 `click` 为 1 的行会送进引擎。

## 引擎在算什么

`suggest_zooms` 接收成片毫秒上的点击 `(t, x, y)` 和互不重叠的保留区间 `[start, end)`。间隔小于等于 2500 毫秒的点击并成一簇，焦点用第一下，时间用最后一下。簇和任一保留区间重叠就整簇跳过。否则：

```text
lo = 第一下之前最近一段保留区间的终点（没有则为 0）
hi = 最后一下之后最近一段保留区间的起点（没有则为成片时长）
start = max(lo, 第一下 - 1000)
end   = min(hi, 最后一下 + 500)
delay = min(500, max(0, 第一下 - start - 500), hi - end)
输出 [start + delay, end + delay, 第一下的 x, 第一下的 y]
```

进入和退出各留 250 毫秒的坡度，点击前先留 1000 毫秒，点击后再停 250 毫秒。`delay` 把整段往后推，坡度长度不变；片头、下一段手动聚焦或成片结尾会把这个延迟限制住。入参不合法时返回 -1，不写输出缓冲。两个动态库对这些输入的结果一致。

## 测试

```sh
python3 timeline/test_plan.py
```

测试会加载 `.build/blood.dylib` 和 `.build/rust.dylib`，核对 2500 毫秒分界、裁剪、变速、保留区间冲突、片尾对延迟的限制、非法输入，以及原工程不被改写。命令行用例依赖 `examples/demo` 里的演示素材（不入库），干净检出后先运行 `make fixture`，或直接用 `make test-timeline`。`end` 为 0 的用例会调用本地 `ffprobe`。
