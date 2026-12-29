#!/usr/bin/env bash
# 双镜离线模拟桌面教程素材生成器（不录屏、无第三方受版权素材、无外部音频、不依赖 FFmpeg）
# 用法：
#   bash tools/generate_demo.sh [--out-dir DIR] [--preview-dir DIR] [--force]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

OUT_DIR="$REPO_ROOT/examples/demo"
PREVIEW_DIR=""
FORCE=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --out-dir)
      OUT_DIR="$2"
      shift 2
      ;;
    --preview-dir)
      PREVIEW_DIR="$2"
      shift 2
      ;;
    --force)
      FORCE=1
      shift
      ;;
    -h|--help)
      echo "用法：bash tools/generate_demo.sh [--out-dir DIR] [--preview-dir DIR] [--force]"
      echo "默认输出目录：examples/demo（生成 screen.mp4、webcam.mov 与 trace.csv）"
      exit 0
      ;;
    *)
      echo "[错误] 未知参数：$1" >&2
      exit 1
      ;;
  esac
done

SRC="$REPO_ROOT/tools/generate_demo.swift"
GEN_DIR="$REPO_ROOT/.build/tools-gen"
BIN="$GEN_DIR/generate_demo"

if [ "$FORCE" -eq 0 ] && [ -z "$PREVIEW_DIR" ] && \
   [ -f "$OUT_DIR/screen.mp4" ] && [ -f "$OUT_DIR/webcam.mov" ] && [ -f "$OUT_DIR/trace.csv" ] && \
   [ "$OUT_DIR/screen.mp4" -nt "$SRC" ] && [ "$OUT_DIR/webcam.mov" -nt "$SRC" ]; then
  echo "[素材] 离线演示素材已存在且为最新：$OUT_DIR/{screen.mp4,webcam.mov,trace.csv}"
  exit 0
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "[错误] 未找到 swiftc，请先安装 Xcode Command Line Tools：xcode-select --install" >&2
  exit 1
fi

mkdir -p "$GEN_DIR" "$OUT_DIR"

if [ ! -x "$BIN" ] || [ "$SRC" -nt "$BIN" ]; then
  echo "[素材] 正在编译离线素材生成器 -> .build/tools-gen/generate_demo ..."
  swiftc -O -target arm64-apple-macos15.0 -swift-version 5 \
    -framework AVFoundation \
    -framework CoreGraphics \
    -framework CoreText \
    -framework CoreVideo \
    -framework CoreMedia \
    -framework ImageIO \
    -framework UniformTypeIdentifiers \
    "$SRC" -o "$BIN"
fi

if [ -n "$PREVIEW_DIR" ]; then
  "$BIN" --out-dir "$OUT_DIR" --preview-dir "$PREVIEW_DIR"
else
  "$BIN" --out-dir "$OUT_DIR"
fi
