#!/bin/bash
# Build Unveil.app without Xcode (SwiftPM + manual bundle assembly).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="Unveil"
BUILD_DIR="$ROOT/.build"
APP="$ROOT/dist/$APP_NAME.app"
ORT_VERSION="1.23.2"
ORT_LIB="$ROOT/tools/ort/runtime/lib/libonnxruntime.$ORT_VERSION.dylib"
MODEL="$ROOT/Model/LaMa.onnx"

if [ ! -f "$ORT_LIB" ]; then
    echo "缺少 ONNX Runtime 动态库：$ORT_LIB" >&2
    echo "请先运行 scripts/fetch_ort.sh" >&2
    exit 1
fi
if [ ! -f "$MODEL" ]; then
    echo "缺少本地模型：$MODEL" >&2
    echo "请先运行 scripts/fetch_model.sh" >&2
    exit 1
fi

export SWIFTPM_MODULECACHE_OVERRIDE="$BUILD_DIR/modulecache"
export CLANG_MODULE_CACHE_PATH="$BUILD_DIR/clang-cache"
export XDG_CACHE_HOME="$BUILD_DIR/xdg-cache"

mkdir -p "$BUILD_DIR/cache" "$BUILD_DIR/config" "$BUILD_DIR/security"

swift build -c release \
    --disable-sandbox \
    --scratch-path "$BUILD_DIR" \
    --cache-path "$BUILD_DIR/cache" \
    --config-path "$BUILD_DIR/config" \
    --security-path "$BUILD_DIR/security" \
    "$@"

BIN="$BUILD_DIR/release/$APP_NAME"
if [ ! -x "$BIN" ]; then
    echo "构建产物不存在：$BIN" >&2
    exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Licenses" "$APP/Contents/Frameworks"

cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
# The dev build links against tools/ort/runtime/lib via an absolute rpath. Strip that
# workspace-specific entry from the shipped binary; "@executable_path/../Frameworks"
# remains and resolves the embedded libonnxruntime dylib.
install_name_tool -delete_rpath "$ROOT/tools/ort/runtime/lib" "$APP/Contents/MacOS/$APP_NAME" 2>/dev/null || true
# Strip local debug symbols so workspace paths are not embedded in the shipped binary.
strip -S "$APP/Contents/MacOS/$APP_NAME" 2>/dev/null || true
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$MODEL" "$APP/Contents/Resources/LaMa.onnx"
cp "$ORT_LIB" "$APP/Contents/Frameworks/libonnxruntime.$ORT_VERSION.dylib"
ln -sf "libonnxruntime.$ORT_VERSION.dylib" "$APP/Contents/Frameworks/libonnxruntime.dylib"

# Third-party notices and licenses.
if [ -d "$ROOT/Resources/Licenses" ]; then
    cp -R "$ROOT/Resources/Licenses/"* "$APP/Contents/Resources/Licenses/" 2>/dev/null || true
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Remove extended attributes that could confuse Gatekeeper on this machine.
xattr -cr "$APP" 2>/dev/null || true

# Ad-hoc code signing (local use). For distribution, replace with Developer ID + notarization.
codesign --force --sign - "$APP/Contents/Frameworks/libonnxruntime.$ORT_VERSION.dylib"
codesign --force --sign - "$APP"

echo "已生成：$APP"
du -sh "$APP"
