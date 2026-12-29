#!/usr/bin/env bash
set -euo pipefail

# Portable Blood engine build & test script for Project 双镜.
# Expected cwd: repository root, with `blood` available on PATH.
# Produces ignored artifacts strictly under `.build/blood*`.

ROOT_DIR="$(pwd)"
PKG_DIR="$ROOT_DIR/blood"
BUILD_DIR="$ROOT_DIR/.build"
DB_DIR="$BUILD_DIR/blood-db"
OUT_DYLIB="$BUILD_DIR/blood.dylib"
OUT_HEADER="$BUILD_DIR/blood.h"

if ! command -v blood >/dev/null 2>&1; then
    echo "error: 'blood' compiler not found on PATH" >&2
    exit 1
fi

mkdir -p "$BUILD_DIR"

MODE="${1:-release}"

case "$MODE" in
    release)
        (
            cd "$PKG_DIR"
            blood --db "$DB_DIR" build duojing \
                --release \
                --opt 3 \
                --lto full \
                --emit cdylib \
                --emit-header "$OUT_HEADER" \
                -o "$OUT_DYLIB"
        )
        ;;
    test)
        (
            cd "$PKG_DIR"
            blood --db "$DB_DIR" check
            blood --db "$DB_DIR" lint
            blood --db "$DB_DIR" test --release
        )
        ;;
    *)
        echo "usage: bash blood/build.sh [release|test]" >&2
        exit 2
        ;;
esac
