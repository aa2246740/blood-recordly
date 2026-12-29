#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$ROOT_DIR/.build"

mkdir -p "$OUT_DIR"
LINK_FLAGS=()
if [[ "$(uname -s)" == Darwin ]]; then
    LINK_FLAGS=(-C link-arg=-Wl,-install_name,@rpath/rust.dylib)
fi

case "${1:-build}" in
    build)
        rustc \
            --edition 2021 \
            --crate-type cdylib \
            --crate-name recordly_rust \
            -C opt-level=3 \
            -C lto=yes \
            "${LINK_FLAGS[@]}" \
            "$ROOT_DIR/rust/src/lib.rs" \
            -o "$OUT_DIR/rust.dylib"
        ;;
    test)
        rustc \
            --edition 2021 \
            --test \
            --crate-name recordly_rust \
            -C opt-level=3 \
            "$ROOT_DIR/rust/src/lib.rs" \
            -o "$OUT_DIR/rust-tests"
        "$OUT_DIR/rust-tests"
        ;;
    *)
        echo "Usage: bash rust/build.sh [build|test]" >&2
        exit 2
        ;;
esac
