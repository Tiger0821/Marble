#!/bin/bash
# Downloads Apple's Core ML build of Depth Anything V2 Small (Apache-2.0, ~50 MB)
# from huggingface.co/apple/coreml-depth-anything-v2-small and compiles it.
set -euo pipefail
cd "$(dirname "$0")/.."

PKG=Models/DepthAnythingV2SmallF16.mlpackage
BASE=https://huggingface.co/apple/coreml-depth-anything-v2-small/resolve/main/DepthAnythingV2SmallF16.mlpackage

mkdir -p "$PKG/Data/com.apple.CoreML/weights"
curl -fSL -o "$PKG/Manifest.json" "$BASE/Manifest.json"
curl -fSL -o "$PKG/Data/com.apple.CoreML/model.mlmodel" "$BASE/Data/com.apple.CoreML/model.mlmodel"
curl -fSL -o "$PKG/Data/com.apple.CoreML/weights/weight.bin" "$BASE/Data/com.apple.CoreML/weights/weight.bin"
xcrun coremlcompiler compile "$PKG" Models
echo "Compiled Models/DepthAnythingV2SmallF16.mlmodelc"
