#!/usr/bin/env bash
# 双镜隔离工具链初始化脚本（make setup）
# 约束：
# - 绝不使用 sudo，绝不修改全局环境或用户 shell 配置文件
# - 先检测 PATH 中是否已有匹配版本的 Blood 0.0.26 与 Rust 1.101.0
# - 未命中时按固定版本与 SHA256 在 .build/tools/ 下完成隔离安装
# - 检测 FFmpeg/ffprobe 可用性，如缺失或损坏则给出 Homebrew 安装/修复提示

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TOOLS_DIR="${DUOJING_TOOLS_DIR:-$REPO_ROOT/.build/tools}"

BLOOD_VERSION="0.0.26"
BLOOD_URL="https://github.com/anomalyco/blood/releases/download/v0.0.26/blood-0.0.26-macos-arm64.tar.gz"
BLOOD_SHA256="d057a989731a975d68da322a5cee546b72dff5a0553ae9a7df0bf3cdbe2bf028"

RUST_VERSION="1.101.0"
RUSTUP_URL="https://sh.rustup.rs"

TMP_ROOT=""
cleanup() {
  if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
    rm -rf "$TMP_ROOT"
  fi
}
trap cleanup EXIT

make_tmp_dir() {
  if [ -z "$TMP_ROOT" ]; then
    mkdir -p "$REPO_ROOT/.build"
    TMP_ROOT="$(mktemp -d "$REPO_ROOT/.build/tools-setup.XXXXXX")"
  fi
}

check_platform() {
  local os arch ver major
  os="$(uname -s)"
  arch="$(uname -m)"
  if [ "$os" != "Darwin" ] || [ "$arch" != "arm64" ]; then
    echo "[错误] 本项目仅支持 Apple Silicon macOS 15+，当前系统为：${os} ${arch}" >&2
    exit 1
  fi
  ver="$(sw_vers -productVersion 2>/dev/null || echo '0')"
  major="${ver%%.*}"
  if [ -z "$major" ] || ! [ "$major" -ge 15 ] 2>/dev/null; then
    echo "[警告] 当前 macOS 版本为 ${ver}，建议在 macOS 15+ 运行。" >&2
  fi
  echo "[环境] macOS ${ver} (${arch})，隔离工具目录：${TOOLS_DIR}"
}

match_blood_version() {
  local bin="$1"
  local out
  [ -x "$bin" ] || return 1
  out="$("$bin" --version 2>/dev/null | head -n 1 || true)"
  printf '%s\n' "$out" | grep -Eq "^blood ${BLOOD_VERSION}([^0-9]|$)"
}

match_rustc_version() {
  local bin="$1"
  local rhome="${2:-}"
  local chome="${3:-}"
  local out
  [ -x "$bin" ] || return 1
  if [ -n "$rhome" ] || [ -n "$chome" ]; then
    out="$(RUSTUP_HOME="$rhome" CARGO_HOME="$chome" "$bin" --version 2>/dev/null | head -n 1 || true)"
  else
    out="$("$bin" --version 2>/dev/null | head -n 1 || true)"
  fi
  printf '%s\n' "$out" | grep -Eq "^rustc ${RUST_VERSION}([^0-9]|$)"
}

setup_blood() {
  local path_blood=""
  local blood_dir="$TOOLS_DIR/blood"
  local archive=""
  local actual_sha=""
  local extract_dir=""

  # 1. 优先检查现有 PATH
  path_blood="$(command -v blood 2>/dev/null || true)"
  if [ -n "$path_blood" ] && match_blood_version "$path_blood"; then
    echo "[Blood] 已在 PATH 中检测到匹配版本：$("$path_blood" --version | head -n 1) ($path_blood)"
    return 0
  fi

  # 2. 检查 .build/tools/blood 是否已就绪
  if [ -d "$blood_dir/std-store" ] && match_blood_version "$blood_dir/blood"; then
    echo "[Blood] 已复用隔离安装：$("$blood_dir/blood" --version | head -n 1) ($blood_dir/blood)"
    return 0
  fi

  # 3. 隔离下载并校验 SHA256 后解压（不 strip 根目录，保持 blood 与 std-store/ 同级）
  make_tmp_dir
  mkdir -p "$TOOLS_DIR"

  if [ -n "${DUOJING_BLOOD_TARBALL:-}" ]; then
    archive="$DUOJING_BLOOD_TARBALL"
    if [ ! -f "$archive" ]; then
      echo "[错误] 指定的 DUOJING_BLOOD_TARBALL 不存在：$archive" >&2
      exit 1
    fi
    echo "[Blood] 使用指定归档文件：$archive"
  else
    archive="$TMP_ROOT/blood-${BLOOD_VERSION}-macos-arm64.tar.gz"
    echo "[Blood] 正在下载 Blood v${BLOOD_VERSION}（macos-arm64）..."
    curl --proto '=https' --tlsv1.2 -fSL --retry 3 --retry-delay 2 -o "$archive" "$BLOOD_URL"
  fi

  actual_sha="$(shasum -a 256 "$archive" | awk '{print $1}')"
  if [ "$actual_sha" != "$BLOOD_SHA256" ]; then
    echo "[错误] Blood 归档 SHA256 校验失败！" >&2
    echo "       期望：$BLOOD_SHA256" >&2
    echo "       实际：$actual_sha" >&2
    exit 1
  fi
  echo "[Blood] SHA256 校验通过：$actual_sha"

  extract_dir="$TMP_ROOT/blood-extract"
  mkdir -p "$extract_dir"
  # 严格保留归档根目录，绝不使用 --strip-components
  tar -xzf "$archive" -C "$extract_dir"

  if [ ! -x "$extract_dir/blood" ] || [ ! -d "$extract_dir/std-store" ]; then
    echo "[错误] 解压结构异常：预期 blood 可执行文件与 std-store/ 位于同一目录。" >&2
    exit 1
  fi

  if ! match_blood_version "$extract_dir/blood"; then
    echo "[错误] 解压后的 blood 版本不匹配 v${BLOOD_VERSION}：$("$extract_dir/blood" --version 2>&1 || true)" >&2
    exit 1
  fi

  rm -rf "$blood_dir"
  mv "$extract_dir" "$blood_dir"
  echo "[Blood] 隔离安装完成：$("$blood_dir/blood" --version | head -n 1) ($blood_dir/blood)"
}

setup_rust() {
  local path_rustc=""
  local rhome="$TOOLS_DIR/rustup"
  local chome="$TOOLS_DIR/cargo"
  local rustup_sh=""

  # 1. 优先检查现有 PATH
  path_rustc="$(command -v rustc 2>/dev/null || true)"
  if [ -n "$path_rustc" ] && match_rustc_version "$path_rustc"; then
    echo "[Rust] 已在 PATH 中检测到匹配版本：$("$path_rustc" --version | head -n 1) ($path_rustc)"
    return 0
  fi

  # 2. 检查隔离目录是否已就绪
  if match_rustc_version "$chome/bin/rustc" "$rhome" "$chome"; then
    echo "[Rust] 已复用隔离安装：$(RUSTUP_HOME="$rhome" CARGO_HOME="$chome" "$chome/bin/rustc" --version | head -n 1) ($chome/bin/rustc)"
    return 0
  fi

  # 3. 隔离安装 Rust 1.101.0 minimal（--no-modify-path，不改动 ~/.rustup 或 ~/.cargo）
  mkdir -p "$rhome" "$chome"

  if [ -x "$chome/bin/rustup" ]; then
    echo "[Rust] 检测到已有隔离 rustup，正在安装工具链 ${RUST_VERSION} (minimal)..."
    RUSTUP_HOME="$rhome" CARGO_HOME="$chome" "$chome/bin/rustup" \
      toolchain install "$RUST_VERSION" --profile minimal --no-self-update
    RUSTUP_HOME="$rhome" CARGO_HOME="$chome" "$chome/bin/rustup" default "$RUST_VERSION"
  else
    make_tmp_dir
    if [ -n "${DUOJING_RUSTUP_INIT:-}" ]; then
      rustup_sh="$DUOJING_RUSTUP_INIT"
      if [ ! -f "$rustup_sh" ]; then
        echo "[错误] 指定的 DUOJING_RUSTUP_INIT 不存在：$rustup_sh" >&2
        exit 1
      fi
      echo "[Rust] 使用指定 rustup 安装脚本：$rustup_sh"
    else
      rustup_sh="$TMP_ROOT/rustup-init.sh"
      echo "[Rust] 正在下载官方 rustup 安装脚本并隔离安装 Rust ${RUST_VERSION} (minimal)..."
      curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --retry-delay 2 -o "$rustup_sh" "$RUSTUP_URL"
    fi

    RUSTUP_HOME="$rhome" \
    CARGO_HOME="$chome" \
    RUSTUP_INIT_SKIP_PATH_CHECK=yes \
    sh "$rustup_sh" -y --no-modify-path --profile minimal --default-toolchain "$RUST_VERSION"
  fi

  if ! match_rustc_version "$chome/bin/rustc" "$rhome" "$chome"; then
    echo "[错误] 隔离安装后的 rustc 版本校验失败。" >&2
    exit 1
  fi
  echo "[Rust] 隔离安装完成：$(RUSTUP_HOME="$rhome" CARGO_HOME="$chome" "$chome/bin/rustc" --version | head -n 1) ($chome/bin/rustc)"
}

check_system_deps() {
  local py_ver="" ff="" fp="" ff_err="" fp_err=""

  # Python 3.9+
  if command -v python3 >/dev/null 2>&1 && \
     python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' 2>/dev/null; then
    py_ver="$(python3 --version 2>&1)"
    echo "[Python] 已就绪：${py_ver} ($(command -v python3))"
  else
    echo "[警告] 未找到 Python 3.9+（python3）。scripts/studio.py 与测试脚本需要 Python 3.9+。" >&2
  fi

  # Xcode Command Line Tools (swiftc / clang)
  if command -v swiftc >/dev/null 2>&1 && command -v clang >/dev/null 2>&1; then
    echo "[Xcode CLT] 已就绪：$(swiftc --version 2>/dev/null | head -n 1)"
  else
    echo "[警告] 未检测到 swiftc 或 clang，构建 macOS 应用与离线演示素材需要 Xcode Command Line Tools：" >&2
    echo "       xcode-select --install" >&2
  fi

  # 附加 Homebrew 默认路径用于只读检测（不修改任何全局配置）
  local probe_path="$PATH"
  for d in /opt/homebrew/bin /usr/local/bin; do
    if [ -d "$d" ]; then
      case ":$probe_path:" in
        *":$d:"*) ;;
        *) probe_path="$probe_path:$d" ;;
      esac
    fi
  done

  ff="$(PATH="$probe_path" command -v ffmpeg 2>/dev/null || true)"
  fp="$(PATH="$probe_path" command -v ffprobe 2>/dev/null || true)"

  if [ -z "$ff" ] || [ -z "$fp" ]; then
    echo ""
    echo "[提示] 未检测到 FFmpeg（ffmpeg / ffprobe）。本脚本不会修改系统全局环境。"
    echo "       如需运行视频导出、studio 测试与演示（make test / make demo），请通过 Homebrew 安装："
    echo "         brew install ffmpeg"
    echo "       （云端构建环境通常已预装 FFmpeg；仅编译引擎 make engines 与生成离线素材 make fixture 不依赖 FFmpeg。）"
    return 0
  fi

  if ff_err="$("$ff" -version 2>&1)" && fp_err="$("$fp" -version 2>&1)"; then
    echo "[FFmpeg] 已就绪：$(printf '%s\n' "$ff_err" | head -n 1) ($ff)"
  else
    echo ""
    echo "[警告] 检测到 FFmpeg ($ff)，但当前无法启动（常见原因为 Homebrew 动态库版本失配）："
    printf '       %s\n' "$(printf '%s\n' "$ff_err" | head -n 2)"
    echo "       本脚本不会执行 sudo 或修改全局环境；如需在本地运行视频导出与演示，请执行："
    echo "         brew reinstall ffmpeg"
    echo "       （如尚未安装 Homebrew，请先参考 https://brew.sh 安装后再执行 brew install ffmpeg。）"
  fi
}

main() {
  check_platform
  setup_blood
  setup_rust
  check_system_deps
  echo ""
  echo "[完成] 双镜开发环境检查与隔离工具链就绪。"
}

main "$@"
