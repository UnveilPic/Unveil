#!/bin/bash
# Run the Swift Testing suite with Command Line Tools only (no Xcode installed).
# Swift Testing ships with the CLT toolchain but lives outside the default search path.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BUILD_DIR="$ROOT/.build"
FW="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
UL="/Library/Developer/CommandLineTools/Library/Developer/usr/lib"

export SWIFTPM_MODULECACHE_OVERRIDE="$BUILD_DIR/modulecache"
export CLANG_MODULE_CACHE_PATH="$BUILD_DIR/clang-cache"
export XDG_CACHE_HOME="$BUILD_DIR/xdg-cache"
mkdir -p "$BUILD_DIR/cache" "$BUILD_DIR/config" "$BUILD_DIR/security"

ARGS=(
    --disable-sandbox
    --scratch-path "$BUILD_DIR"
    --cache-path "$BUILD_DIR/cache"
    --config-path "$BUILD_DIR/config"
    --security-path "$BUILD_DIR/security"
)
# Command Line Tools ship Swift Testing outside the default framework search path.
if [ -d "$FW/Testing.framework" ]; then
    ARGS+=(
        -Xswiftc -F -Xswiftc "$FW"
        -Xlinker -F -Xlinker "$FW"
        -Xlinker -rpath -Xlinker "$FW"
        -Xlinker -rpath -Xlinker "$UL"
    )
fi
exec swift test "${ARGS[@]}" "$@"
