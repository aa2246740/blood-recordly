# 双镜构建与演示工具说明（`tools/`）

本目录提供双镜（macOS 15+ Apple Silicon）的隔离工具链管理与离线演示素材生成脚本，全部脚本均以**仓库根目录**为工作目录运行，不使用 `sudo`，不修改全局系统环境。

## 工具清单

### 1. `tools/setup.sh`（对应 `make setup`）

初始化或复用隔离工具链，并检查系统依赖：

- **Blood `v0.0.26`**：优先复用 `PATH` 中已匹配的 `blood 0.0.26`；未命中时从官方发布包下载 `blood-0.0.26-macos-arm64.tar.gz`，强制校验 SHA256 `d057a989731a975d68da322a5cee546b72dff5a0553ae9a7df0bf3cdbe2bf028`，不剥离根目录直接解压到 `.build/tools/blood/`（保持 `blood` 与 `std-store/` 同级）。
- **Rust `1.101.0` (minimal)**：优先复用 `PATH` 中已匹配的 `rustc 1.101.0`；未命中时通过官方 `rustup`（`--no-modify-path --profile minimal --default-toolchain 1.101.0`）隔离安装到 `.build/tools/rustup` 与 `.build/tools/cargo`。
- **FFmpeg / ffprobe**：只读检测是否可用（包含动态库可运行性检查）；缺失或损坏时报告并通过提示引导使用 Homebrew 安装或修复（`brew install ffmpeg` / `brew reinstall ffmpeg`）。

常用环境变量覆盖（可选，用于离线或自定义测试）：

- `DUOJING_TOOLS_DIR`：指定隔离工具目录，默认 `.build/tools`。
- `DUOJING_BLOOD_TARBALL`：指定本地 Blood 归档路径（仍强制校验 SHA256）。
- `DUOJING_RUSTUP_INIT`：指定本地 `rustup-init.sh` 路径。

```bash
bash tools/setup.sh
```

### 2. `tools/env.sh`

按固定优先级解析当前仓库的 Blood `0.0.26` 与 Rust `1.101.0`（优先匹配现有 `PATH`，其次 `.build/tools/`），可 `source` 或以命令包装方式执行：

```bash
# 查看当前解析结果
bash tools/env.sh --print

# 在已注入工具链的环境中执行单步脚本
bash tools/env.sh --require-blood -- bash blood/build.sh
bash tools/env.sh --require-rust -- bash rust/build.sh
```

### 3. `tools/generate_demo.sh` 与 `tools/generate_demo.swift`（对应 `make fixture`）

使用 macOS 系统原生 `Swift` + `CoreGraphics` + `CoreText` + `AVFoundation` 完全离线生成一套原创中文桌面教程素材（不录屏、无受版权保护的素材或外部音频、不依赖 FFmpeg `drawtext`）：

- `examples/demo/screen.mp4`：`1280×720`、`30 fps`、`8.0 秒` H.264 模拟 macOS 桌面应用界面（不预绘鼠标，留给双镜引擎根据 `trace.csv` 平滑合成指针与点击水波纹）。
- `examples/demo/webcam.mov`：`480×360`、`30 fps`、`8.0 秒` H.264 原创极简模拟主讲机位，用于验证画中画导入。
- `examples/demo/trace.csv`：`240` 帧指针与点击轨迹（含 `1400 ms` 点击「自动运镜聚焦」与 `3600 ms` 点击「开始预览渲染」两次事件）。

```bash
# 生成或增量更新默认示例素材
bash tools/generate_demo.sh

# 强制重新生成，或输出到自定义目录
bash tools/generate_demo.sh --force
bash tools/generate_demo.sh --out-dir .build/tools-custom-demo
```

## 可复用演示工程（`examples/demo/project.json`）

版本库中只保存 `examples/demo/project.json`。运行 `make fixture` 或 `make demo` 时，工具会在同目录生成 `trace.csv`、`screen.mp4` 和 `webcam.mov`。示例包括自动运镜、5.7 至 7.2 秒的手动特写、中文字幕和画中画。删除工程里的 `webcam` 字段即可关闭画中画。

```bash
# 先生成离线素材并编译双引擎
make fixture engines

# 使用 scripts/studio.py 预览或导出演示片
python3 scripts/studio.py preview examples/demo/project.json .build/demo/preview_blood.png --engine blood --time 1.65
python3 scripts/studio.py export  examples/demo/project.json .build/demo/demo_blood.mp4   --engine blood
```

或直接运行 `make demo`，一次产出 Blood / Rust 双引擎演示视频与对照预览帧到 `.build/demo/`。
