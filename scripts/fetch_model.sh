#!/bin/bash
# Fetch the LaMa ONNX model used by the local engine.
# Model: rahmanazhar/lama-onnx-int8 v1 (Apache-2.0, derived from Carve/LaMa-ONNX /
# advimman/lama). Verified by SHA-256.
# Usage: scripts/fetch_model.sh [mirror-prefix]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MIRROR_PREFIX="${1:-}"
SHA256="9946360396cf828fbcaa3455a9dffe43fb9524254ed88852283cddb1432929c7"
URL="${MIRROR_PREFIX}https://github.com/rahmanazhar/lama-onnx-int8/releases/download/v1/lama_int8.onnx"
TARGET="$ROOT/Model/LaMa.onnx"

mkdir -p "$ROOT/Model"
TMP="$TARGET.download"
echo "下载模型（约 94MB）..."
curl -fL --retry 3 -o "$TMP" "$URL"
echo "$SHA256  $TMP" | shasum -a 256 -c -
mv "$TMP" "$TARGET"
echo "模型已就绪：$TARGET"
