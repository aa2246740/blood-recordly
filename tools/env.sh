#!/usr/bin/env bash
# 双镜工具链环境解析脚本（可 source 或以命令行包装方式运行）
# 用法：
#   source tools/env.sh
#   bash tools/env.sh [--require-blood] [--require-rust] [--require-ffmpeg] [--require-swift] -- <命令> [参数...]
#   bash tools/env.sh --print

_duojing_env_is_sourced=0
if [ "${BASH_SOURCE[0]}" != "$0" ]; then
  _duojing_env_is_sourced=1
fi

if [ "$_duojing_env_is_sourced" -eq 0 ]; then
  set -euo pipefail
fi

_duojing_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DUOJING_ROOT="$(cd "$_duojing_script_dir/.." && pwd)"
DUOJING_TOOLS_DIR="${DUOJING_TOOLS_DIR:-$DUOJING_ROOT/.build/tools}"

DUOJING_BLOOD_VERSION="0.0.26"
DUOJING_RUST_VERSION="1.101.0"

_duojing_match_blood_bin() {
  local bin="$1"
  local ver
  [ -x "$bin" ] || return 1
  ver="$("$bin" --version 2>/dev/null | head -n 1 || true)"
  printf '%s\n' "$ver" | grep -Eq "^blood ${DUOJING_BLOOD_VERSION}([^0-9]|$)"
}

_duojing_match_rustc_bin() {
  local bin="$1"
  local rhome="${2:-}"
  local chome="${3:-}"
  local ver
  [ -x "$bin" ] || return 1
  if [ -n "$rhome" ] || [ -n "$chome" ]; then
    ver="$(RUSTUP_HOME="$rhome" CARGO_HOME="$chome" "$bin" --version 2>/dev/null | head -n 1 || true)"
  else
    ver="$("$bin" --version 2>/dev/null | head -n 1 || true)"
  fi
  printf '%s\n' "$ver" | grep -Eq "^rustc ${DUOJING_RUST_VERSION}([^0-9]|$)"
}

_duojing_append_homebrew_if_present() {
  local dir
  for dir in /opt/homebrew/bin /usr/local/bin; do
    if [ -d "$dir" ]; then
      case ":$PATH:" in
        *":$dir:"*) ;;
        *) PATH="$PATH:$dir" ;;
      esac
    fi
  done
  export PATH
}

_duojing_resolve_blood() {
  local cur=""
  DUOJING_BLOOD_BIN=""
  DUOJING_BLOOD_SOURCE=""

  # 1. 优先复用 PATH 上已匹配版本的 blood
  cur="$(command -v blood 2>/dev/null || true)"
  if [ -n "$cur" ] && _duojing_match_blood_bin "$cur"; then
    DUOJING_BLOOD_BIN="$cur"
    DUOJING_BLOOD_SOURCE="PATH"
    return 0
  fi

  # 2. 其次使用 make setup 安装在 .build/tools/blood 的隔离工具链
  if [ -d "$DUOJING_TOOLS_DIR/blood/std-store" ] && _duojing_match_blood_bin "$DUOJING_TOOLS_DIR/blood/blood"; then
    PATH="$DUOJING_TOOLS_DIR/blood:$PATH"
    export PATH
    DUOJING_BLOOD_BIN="$DUOJING_TOOLS_DIR/blood/blood"
    DUOJING_BLOOD_SOURCE=".build/tools"
    return 0
  fi

  return 1
}

_duojing_resolve_rust() {
  local cur=""
  DUOJING_RUSTC_BIN=""
  DUOJING_RUST_SOURCE=""

  # 1. 优先复用 PATH 上已匹配版本的 rustc
  cur="$(command -v rustc 2>/dev/null || true)"
  if [ -n "$cur" ] && _duojing_match_rustc_bin "$cur"; then
    DUOJING_RUSTC_BIN="$cur"
    DUOJING_RUST_SOURCE="PATH"
    return 0
  fi

  # 2. 其次使用 make setup 安装在 .build/tools/{rustup,cargo} 的隔离工具链
  if _duojing_match_rustc_bin "$DUOJING_TOOLS_DIR/cargo/bin/rustc" \
      "$DUOJING_TOOLS_DIR/rustup" "$DUOJING_TOOLS_DIR/cargo"; then
    export RUSTUP_HOME="$DUOJING_TOOLS_DIR/rustup"
    export CARGO_HOME="$DUOJING_TOOLS_DIR/cargo"
    PATH="$DUOJING_TOOLS_DIR/cargo/bin:$PATH"
    export PATH
    DUOJING_RUSTC_BIN="$DUOJING_TOOLS_DIR/cargo/bin/rustc"
    DUOJING_RUST_SOURCE=".build/tools"
    return 0
  fi

  return 1
}

_duojing_check_ffmpeg() {
  local ff="" fp="" err=""
  ff="$(command -v ffmpeg 2>/dev/null || true)"
  fp="$(command -v ffprobe 2>/dev/null || true)"
  if [ -z "$ff" ] || [ -z "$fp" ]; then
    echo "[错误] 未在 PATH 中找到 ffmpeg 或 ffprobe。" >&2
    echo "       请使用 Homebrew 安装：brew install ffmpeg" >&2
    return 1
  fi
  if ! err="$("$ff" -version 2>&1 >/dev/null)"; then
    echo "[错误] 检测到 ffmpeg ($ff)，但无法正常运行：" >&2
    printf '       %s\n' "$(printf '%s\n' "$err" | head -n 2)" >&2
    echo "       请使用 Homebrew 修复或重装：brew reinstall ffmpeg" >&2
    return 1
  fi
  if ! err="$("$fp" -version 2>&1 >/dev/null)"; then
    echo "[错误] 检测到 ffprobe ($fp)，但无法正常运行：" >&2
    printf '       %s\n' "$(printf '%s\n' "$err" | head -n 2)" >&2
    echo "       请使用 Homebrew 修复或重装：brew reinstall ffmpeg" >&2
    return 1
  fi
  return 0
}

_duojing_append_homebrew_if_present
_duojing_resolve_blood || true
_duojing_resolve_rust || true
export DUOJING_ROOT DUOJING_TOOLS_DIR DUOJING_BLOOD_BIN DUOJING_BLOOD_SOURCE DUOJING_RUSTC_BIN DUOJING_RUST_SOURCE

if [ "$_duojing_env_is_sourced" -eq 0 ]; then
  _req_blood=0
  _req_rust=0
  _req_ffmpeg=0
  _req_swift=0
  _do_print=0

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --require-blood) _req_blood=1; shift ;;
      --require-rust) _req_rust=1; shift ;;
      --require-ffmpeg) _req_ffmpeg=1; shift ;;
      --require-swift) _req_swift=1; shift ;;
      --print) _do_print=1; shift ;;
      --) shift; break ;;
      -h|--help)
        echo "用法：bash tools/env.sh [--require-blood] [--require-rust] [--require-ffmpeg] [--require-swift] [--print] [-- 命令...]"
        exit 0
        ;;
      *) break ;;
    esac
  done

  if [ "$_req_blood" -eq 1 ] && [ -z "${DUOJING_BLOOD_BIN:-}" ]; then
    echo "[错误] 未找到 Blood ${DUOJING_BLOOD_VERSION}。请先在仓库根目录运行：make setup" >&2
    exit 1
  fi

  if [ "$_req_rust" -eq 1 ] && [ -z "${DUOJING_RUSTC_BIN:-}" ]; then
    echo "[错误] 未找到 Rust ${DUOJING_RUST_VERSION}。请先在仓库根目录运行：make setup" >&2
    exit 1
  fi

  if [ "$_req_swift" -eq 1 ] && ! command -v swiftc >/dev/null 2>&1; then
    echo "[错误] 未找到 swiftc。请先安装 Xcode Command Line Tools：xcode-select --install" >&2
    exit 1
  fi

  if [ "$_req_ffmpeg" -eq 1 ]; then
    _duojing_check_ffmpeg
  fi

  if [ "$_do_print" -eq 1 ]; then
    echo "DUOJING_ROOT=$DUOJING_ROOT"
    echo "DUOJING_TOOLS_DIR=$DUOJING_TOOLS_DIR"
    echo "BLOOD=${DUOJING_BLOOD_BIN:-<未找到>} (${DUOJING_BLOOD_SOURCE:-无})"
    echo "RUSTC=${DUOJING_RUSTC_BIN:-<未找到>} (${DUOJING_RUST_SOURCE:-无})"
    echo "RUSTUP_HOME=${RUSTUP_HOME:-<未设置>}"
    echo "CARGO_HOME=${CARGO_HOME:-<未设置>}"
    echo "FFMPEG=$(command -v ffmpeg 2>/dev/null || echo '<未找到>')"
    echo "FFPROBE=$(command -v ffprobe 2>/dev/null || echo '<未找到>')"
    exit 0
  fi

  if [ "$#" -gt 0 ]; then
    cd "$DUOJING_ROOT"
    exec "$@"
  fi
fi
