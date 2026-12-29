#!/bin/bash
# 在已登录的 macOS 桌面上运行，需要与应用相同的编译环境。
set -euo pipefail
cd "$(dirname "$0")/../.."
bash tools/generate_demo.sh
if [[ ! -f .build/rust.dylib ]]; then make engine-rust; fi
swiftc -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library -Onone \
  -module-cache-path .build/mac-work/module-cache -D STUDIO_SHOTS -D DUOJING_HAS_X264 \
  -import-objc-header mac/Tools/CameraTrack.h .build/rust.dylib -Xlinker -rpath -Xlinker @executable_path \
  mac/Sources/{Core,Recording,Shared/OS,App}/*.swift mac/Tests/StudioShots.swift -o .build/studio-shots
.build/studio-shots
