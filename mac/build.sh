#!/usr/bin/env bash
# 双镜 macOS 应用构建脚本（在仓库根目录运行：bash mac/build.sh）
#   bash mac/build.sh          构建 .build/双镜.app 并运行自检
#   bash mac/build.sh app      只构建应用
#   bash mac/build.sh exporter 构建并预热硬件导出器
#   bash mac/build.sh test     只编译并运行自检（.build/mac-tests）
# 可选环境变量：
#   DUOJING_MEDIA_BIN=目录   构建时把该目录中的 ffmpeg / ffprobe 复制进 Resources/bin/，运行时优先使用
#   DUOJING_X264_PREFIX=目录 指定 x264 静态库和头文件，设为 off 可只构建省电硬编
#   DUOJING_DEBUG=1          以 -Onone -g 构建
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MODE="${1:-all}"
APP_NAME="双镜"
EXE="ShuangJing"
APP=".build/${APP_NAME}.app"
WORK=".build/mac-work"
TARGET="arm64-apple-macos15.0"
SDK="$(xcrun --sdk macosx --show-sdk-path)"

if [[ "${DUOJING_DEBUG:-0}" == "1" ]]; then OPT=(-Onone -g); else OPT=(-O -whole-module-optimization); fi
# 命令行 swiftc 不会自动加载 SwiftUI 宏插件
PLUGIN_DIR="$(dirname "$(xcrun --find swiftc)")/../lib/swift/host/plugins"
PLUGIN=()
if [[ -d "$PLUGIN_DIR" ]]; then PLUGIN=(-plugin-path "$PLUGIN_DIR"); fi
COMMON=(-sdk "$SDK" -target "$TARGET" -swift-version 5 -module-cache-path "$WORK/module-cache" "${PLUGIN[@]}")

mkdir -p "$WORK"

# Swift 和 Rust 共用 C 头文件，动态库按可执行文件位置查找。
CAMERA=(-import-objc-header mac/Tools/CameraTrack.h .build/rust.dylib)
LOCAL_RPATH=(-Xlinker -rpath -Xlinker @executable_path)
if [[ ! -f .build/rust.dylib || rust/build.sh -nt .build/rust.dylib ]] ||
   [[ -n "$(find rust/src -name '*.rs' -newer .build/rust.dylib -print -quit)" ]]; then
  bash tools/env.sh --require-rust -- bash rust/build.sh
fi

find_x264() {
  local prefix
  if [[ -n "${DUOJING_X264_PREFIX:-}" ]]; then
    prefix="$DUOJING_X264_PREFIX"
  elif command -v pkg-config >/dev/null && pkg-config --exists x264; then
    prefix="$(pkg-config --variable=prefix x264)"
  else
    prefix=/opt/homebrew/opt/x264
  fi
  if [[ -f "$prefix/lib/libx264.a" && -f "$prefix/include/x264.h" ]]; then
    printf '%s' "$prefix"
  fi
}

build_exporter() {
  echo "› 编译硬件导出器"
  local -a sources encoder_flags
  local prefix
  prefix="$(find_x264)"
  encoder_flags=("${CAMERA[@]}")
  rm -f "$WORK/x264-COPYING"
  if [[ -n "$prefix" ]]; then
    echo "  使用 x264 多核编码和 VideoToolbox 硬编"
    clang -target "$TARGET" -isysroot "$SDK" -O3 -std=c11 -Wall -Wextra \
      -I"$prefix/include" -c mac/Tools/X264Bridge.c -o "$WORK/X264Bridge.o"
    encoder_flags=(-D DUOJING_HAS_X264 -import-objc-header mac/Tools/X264Bridge.h
                   .build/rust.dylib "$WORK/X264Bridge.o" "$prefix/lib/libx264.a")
    if [[ -f "$prefix/COPYING" ]]; then install -m 644 "$prefix/COPYING" "$WORK/x264-COPYING"; fi
  else
    echo "  未找到 x264 静态库，自动使用 VideoToolbox 硬编"
  fi
  sources=(mac/Sources/Core/{CameraTrack,L10n,Project,Trace}.swift
                 mac/Tools/{NativeExporter,PersonMask}.swift mac/Tools/Export/*.swift)
  swiftc "${COMMON[@]}" "${OPT[@]}" -parse-as-library "${encoder_flags[@]}" "${LOCAL_RPATH[@]}" \
    "${sources[@]}" -o .build/duojing-export
  cp mac/Tools/Export/Compose.metal .build/Compose.metal
  .build/duojing-export warmup || echo "暂时无法预热 Metal，首次导出时会重试。" >&2
}

core_sources() { find mac/Sources/Core mac/Sources/Shared/OS -name '*.swift' | LC_ALL=C sort; }
all_sources() { find mac/Sources -name '*.swift' | LC_ALL=C sort; }

build_icon() {
  local icns="$WORK/AppIcon.icns"
  if [[ -f "$icns" && "$icns" -nt mac/Tools/IconGen.swift ]]; then return; fi
  echo "› 生成应用图标"
  swiftc "${COMMON[@]}" -O mac/Tools/IconGen.swift -o "$WORK/icongen"
  rm -rf "$WORK/AppIcon.iconset"
  "$WORK/icongen" "$WORK/AppIcon.iconset"
  iconutil -c icns "$WORK/AppIcon.iconset" -o "$icns"
}

build_app() {
  if [[ "${DUOJING_EXPORTER_BUILT:-0}" != "1" ]]; then build_exporter; fi
  if [[ -n "$(find_x264)" ]]; then COMMON+=(-D DUOJING_HAS_X264); fi
  echo "› 编译 Swift 源码（$(all_sources | wc -l | tr -d ' ') 个文件）"
  # shellcheck disable=SC2046
  swiftc "${COMMON[@]}" "${OPT[@]}" -parse-as-library \
    -framework SwiftUI -framework AppKit -framework AVFoundation -framework AVKit \
    -framework ScreenCaptureKit -framework CoreMedia -framework QuartzCore -framework UniformTypeIdentifiers \
    "${CAMERA[@]}" -Xlinker -rpath -Xlinker @executable_path/../Resources/.build \
    $(all_sources | tr '\n' ' ') -o "$WORK/$EXE"
  swiftc "${COMMON[@]}" "${OPT[@]}" -emit-library mac/Tools/PersonMask.swift -o .build/person_mask.dylib

  build_icon

  echo "› 组装应用包"
  local stage="$WORK/stage/${APP_NAME}.app"
  rm -rf "$WORK/stage"
  mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
  cp "$WORK/$EXE" "$stage/Contents/MacOS/$EXE"
  cp mac/Info.plist "$stage/Contents/Info.plist"
  plutil -replace CFBundleDisplayName -string metal-rec "$stage/Contents/Info.plist"
  bash tools/generate_demo.sh
  mkdir -p "$stage/Contents/Resources/demo"
  cp examples/demo/{project.json,trace.csv,screen.mp4,webcam.mov} "$stage/Contents/Resources/demo/"
  printf 'APPL????' > "$stage/Contents/PkgInfo"
  cp "$WORK/AppIcon.icns" "$stage/Contents/Resources/AppIcon.icns"
  if [[ -d mac/Resources ]]; then
    rsync -a mac/Resources/ "$stage/Contents/Resources/"
  fi
  plutil -lint "$stage/Contents/Info.plist" >/dev/null

  # 渲染脚本与引擎库：保持仓库相对布局（Resources/scripts、Resources/.build/*.dylib）
  if [[ -f scripts/studio.py ]]; then
    mkdir -p "$stage/Contents/Resources/scripts"
    rsync -a --exclude '__pycache__' --exclude '*.pyc' --exclude '.DS_Store' scripts/ "$stage/Contents/Resources/scripts/"
    echo "  已内置 scripts/"
  else
    echo "  ⚠️ 未找到 scripts/studio.py，开发模式下运行时将回退到仓库目录"
  fi
  mkdir -p "$stage/Contents/Resources/.build"
  cp .build/duojing-export .build/Compose.metal "$stage/Contents/Resources/.build/"
  local lib
  if [[ -f "$WORK/x264-COPYING" ]]; then cp "$WORK/x264-COPYING" "$stage/Contents/Resources/"; fi
  for lib in blood rust person_mask; do
    if [[ -f ".build/${lib}.dylib" ]]; then
      mkdir -p "$stage/Contents/Resources/.build"
      cp ".build/${lib}.dylib" "$stage/Contents/Resources/.build/${lib}.dylib"
      echo "  已内置 .build/${lib}.dylib"
    else
      echo "  ⚠️ 未找到 .build/${lib}.dylib"
    fi
  done

  # 可选：应用私有 ffmpeg / ffprobe（仅本地构建使用）
  if [[ -n "${DUOJING_MEDIA_BIN:-}" ]]; then
    mkdir -p "$stage/Contents/Resources/bin"
    local tool
    for tool in ffmpeg ffprobe; do
      if [[ -x "${DUOJING_MEDIA_BIN}/${tool}" ]]; then
        cp -L "${DUOJING_MEDIA_BIN}/${tool}" "$stage/Contents/Resources/bin/${tool}"
        chmod 755 "$stage/Contents/Resources/bin/${tool}"
        echo "  已复制 ${tool} → Resources/bin/"
      else
        echo "  ⚠️ DUOJING_MEDIA_BIN 中没有可执行的 ${tool}"
      fi
    done
  fi

  # 临时（ad-hoc）签名，便于系统识别录屏权限；不需要开发者证书
  codesign --force --sign - --timestamp=none "$stage" >/dev/null 2>&1 || echo "  ⚠️ ad-hoc 签名失败（不影响开发运行）"

  rm -rf "$APP" .build/metal-rec.app
  mv "$stage" "$APP"
  ditto "$APP" .build/metal-rec.app
  rm -rf "$WORK/stage"
  echo "✓ 已生成 $APP"
}

build_tests() {
  echo "› 编译自检"
  # shellcheck disable=SC2046
  swiftc "${COMMON[@]}" -Onone "${CAMERA[@]}" "${LOCAL_RPATH[@]}" $(core_sources | tr '\n' ' ') mac/Tests/main.swift -o .build/mac-tests
  echo "› 运行自检"
  .build/mac-tests
}

case "$MODE" in
  app) build_app ;;
  exporter) build_exporter ;;
  test) build_tests ;;
  all) build_app; build_tests ;;
  *) echo "用法：bash mac/build.sh [all|app|test|exporter]" >&2; exit 2 ;;
esac
