#!/usr/bin/env bash
# 双镜 macOS 应用构建脚本（在仓库根目录运行：bash mac/build.sh）
#   bash mac/build.sh          构建 .build/双镜.app 并运行自检
#   bash mac/build.sh app      只构建应用
#   bash mac/build.sh exporter 构建并预热硬件导出器
#   bash mac/build.sh test     只编译并运行自检（.build/mac-tests）
# 可选环境变量：
#   DUOJING_MEDIA_BIN=目录   构建时把该目录中的 ffmpeg / ffprobe 复制进 Resources/bin/，运行时优先使用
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

build_exporter() {
  echo "› 编译硬件导出器"
  local -a sources
  sources=(mac/Sources/Core/{CameraTrack,Project,Trace}.swift
                 mac/Tools/{NativeExporter,PersonMask}.swift mac/Tools/Export/*.swift)
  swiftc "${COMMON[@]}" "${OPT[@]}" -parse-as-library "${CAMERA[@]}" "${LOCAL_RPATH[@]}" \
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
  printf 'APPL????' > "$stage/Contents/PkgInfo"
  cp "$WORK/AppIcon.icns" "$stage/Contents/Resources/AppIcon.icns"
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

  rm -rf "$APP"
  mv "$stage" "$APP"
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
