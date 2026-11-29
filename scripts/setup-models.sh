#!/bin/bash
# Fetch the face models and convert them to compiled Core ML models in ./Models.
#
#   Models/FaceDetector.mlmodelc   SCRFD-10GF detector (5 keypoints)
#   Models/FaceEmbedder.mlmodelc   ArcFace R50 embedding (512-d)
#
# Source: InsightFace "buffalo_l" pack (pretrained models are licensed for
# non-commercial use only — fine for a personal photo library).
# Needs: uv (brew install uv), Xcode command line tools, ~1.5 GB temporary disk.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODELS="$ROOT/Models"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [[ -d "$MODELS/FaceDetector.mlmodelc" && -d "$MODELS/FaceEmbedder.mlmodelc" && "${1:-}" != "--force" ]]; then
  echo "Models already present in $MODELS (use --force to rebuild)."
  exit 0
fi

mkdir -p "$MODELS"
if [[ ! -f "$MODELS/det_10g.onnx" || ! -f "$MODELS/w600k_r50.onnx" ]]; then
  echo "Downloading buffalo_l…"
  curl -L --fail -o "$WORK/buffalo_l.zip" \
    https://github.com/deepinsight/insightface/releases/download/v0.7/buffalo_l.zip
  unzip -o -q "$WORK/buffalo_l.zip" det_10g.onnx w600k_r50.onnx -d "$MODELS"
fi

echo "Creating conversion environment…"
uv venv --python 3.12 -q "$WORK/venv"
uv pip install -q --python "$WORK/venv/bin/python" torch coremltools onnx onnx2torch "numpy<2.4" pillow

echo "Converting to Core ML…"
"$WORK/venv/bin/python" "$ROOT/scripts/convert_models.py" "$MODELS" "$WORK/out"

echo "Compiling…"
for name in FaceDetector FaceEmbedder; do
  rm -rf "$MODELS/$name.mlmodelc"
  xcrun coremlcompiler compile "$WORK/out/$name.mlpackage" "$MODELS" >/dev/null
done
rm -f "$MODELS"/*.onnx
echo "Done:"
du -sh "$MODELS"/*.mlmodelc
