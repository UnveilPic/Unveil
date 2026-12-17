#!/bin/bash
# Fetch ONNX Runtime 1.23.2 (macOS x86_64) and stage headers + dylib for SwiftPM.
# Usage: scripts/fetch_ort.sh [mirror-prefix]
# Downloads are verified by ONNX Runtime's release archive layout; use an official
# source or a trusted GitHub mirror.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="1.23.2"
MACHINE_ARCH="$(uname -m)"
case "$MACHINE_ARCH" in
    x86_64) ORT_ARCH="x86_64" ;;
    arm64)  ORT_ARCH="arm64" ;;
    *) echo "不支持的架构：$MACHINE_ARCH" >&2; exit 1 ;;
esac
ARCHIVE="onnxruntime-osx-$ORT_ARCH-$VERSION.tgz"
MIRROR_PREFIX="${1:-}"
DIR="$ROOT/tools/ort"
mkdir -p "$DIR/runtime/lib" "$DIR/runtime/include"

TMP="$DIR/$ARCHIVE"
if [ ! -f "$TMP" ]; then
    curl -fL --retry 3 -o "$TMP" "${MIRROR_PREFIX}https://github.com/microsoft/onnxruntime/releases/download/v$VERSION/$ARCHIVE"
fi

rm -rf "$DIR/extracted"
mkdir -p "$DIR/extracted"
tar xzf "$TMP" -C "$DIR/extracted"
SRC="$DIR/extracted/onnxruntime-osx-$ORT_ARCH-$VERSION"
cp "$SRC/lib/libonnxruntime.$VERSION.dylib" "$DIR/runtime/lib/"
ln -sf "libonnxruntime.$VERSION.dylib" "$DIR/runtime/lib/libonnxruntime.dylib"
cp -R "$SRC/include/"* "$DIR/runtime/include/"
cp "$SRC/LICENSE" "$DIR/runtime/LICENSE"
cp "$SRC/ThirdPartyNotices.txt" "$DIR/runtime/ThirdPartyNotices.txt"

# Keep the C API headers next to the shim so the build does not depend on
# external include paths.
cp "$SRC/include/onnxruntime_c_api.h" "$ROOT/Sources/COrt/include/"
cp "$SRC/include/onnxruntime_ep_c_api.h" "$ROOT/Sources/COrt/include/"

echo "ONNX Runtime $VERSION 已就绪：$DIR/runtime"
