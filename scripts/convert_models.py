#!/usr/bin/env python3
"""Convert the InsightFace buffalo_l ONNX models to Core ML.

  det_10g.onnx    (SCRFD face detector, 5 keypoints)  -> FaceDetector.mlpackage
  w600k_r50.onnx  (ArcFace R50 face embedding, 512-d)  -> FaceEmbedder.mlpackage

Both models take RGB images; normalisation is baked into the Core ML image input,
so the app just hands over a pixel buffer.

Usage: convert_models.py <dir with .onnx files> <output dir>
Requires: torch, coremltools, onnx, onnx2torch, numpy  (see scripts/setup-models.sh)
"""
import sys
from pathlib import Path

import coremltools as ct
import numpy as np
import onnx
import torch
from onnx2torch import convert as onnx_to_torch

DET_SIZE = 640


def fix_input_shape(model: onnx.ModelProto, shape: list[int]) -> onnx.ModelProto:
    dims = model.graph.input[0].type.tensor_type.shape.dim
    for dim, value in zip(dims, shape):
        dim.ClearField("dim_param")
        dim.dim_value = value
    return model


class Detector(torch.nn.Module):
    """Wraps SCRFD so the nine outputs come back in a fixed, named order."""

    def __init__(self, net: torch.nn.Module, order: list[int]):
        super().__init__()
        self.net = net
        self.order = order

    def forward(self, image):
        outs = self.net(image)
        return tuple(outs[i] for i in self.order)


def convert_embedder(src: Path, dst: Path) -> None:
    model = fix_input_shape(onnx.load(str(src)), [1, 3, 112, 112])
    net = onnx_to_torch(model).eval()
    example = torch.rand(1, 3, 112, 112) * 2 - 1
    with torch.no_grad():
        reference = net(example).numpy()
    traced = torch.jit.trace(net, example, check_trace=False)
    ml = ct.convert(
        traced,
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.macOS14,
        # Full precision: recognition across ages leans on small similarity differences.
        compute_precision=ct.precision.FLOAT32,
        inputs=[ct.ImageType(name="image", shape=(1, 3, 112, 112), scale=1 / 127.5,
                             bias=[-1.0, -1.0, -1.0], color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name="embedding")],
    )
    ml.short_description = "ArcFace R50 (WebFace600K) face embedding, 512-d. InsightFace buffalo_l."
    ml.save(str(dst))

    # Fidelity check: feed the same pixels through Core ML and compare directions.
    from PIL import Image
    pixels = np.clip((example.numpy()[0].transpose(1, 2, 0) + 1) * 127.5, 0, 255).round().astype(np.uint8)
    with torch.no_grad():
        ref = net(torch.from_numpy(pixels.astype(np.float32).transpose(2, 0, 1)[None] / 127.5 - 1)).numpy()[0]
    got = ml.predict({"image": Image.fromarray(pixels)})["embedding"][0]
    cos = float(np.dot(ref, got) / (np.linalg.norm(ref) * np.linalg.norm(got)))
    print(f"embedder: output {reference.shape}, cosine(torch, coreml) = {cos:.5f}")
    assert cos > 0.995, "embedder conversion drifted"


def convert_detector(src: Path, dst: Path) -> None:
    model = fix_input_shape(onnx.load(str(src)), [1, 3, DET_SIZE, DET_SIZE])
    net = onnx_to_torch(model).eval()
    example = torch.rand(1, 3, DET_SIZE, DET_SIZE) * 2 - 1
    with torch.no_grad():
        outs = net(example)
    shapes = [tuple(o.shape) for o in outs]
    print("detector raw outputs:", shapes)

    # Identify outputs by (anchor count, channels): strides 8/16/32, two anchors each.
    names, order = [], []
    for kind, channels in (("score", 1), ("bbox", 4), ("kps", 10)):
        for stride in (8, 16, 32):
            count = (DET_SIZE // stride) ** 2 * 2
            index = next(i for i, s in enumerate(shapes) if s[-1] == channels and s[-2] == count)
            order.append(index)
            names.append(f"{kind}_{stride}")
    wrapped = Detector(net, order).eval()
    traced = torch.jit.trace(wrapped, example, check_trace=False)
    ml = ct.convert(
        traced,
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.macOS14,
        compute_precision=ct.precision.FLOAT32,
        inputs=[ct.ImageType(name="image", shape=(1, 3, DET_SIZE, DET_SIZE), scale=1 / 128.0,
                             bias=[-127.5 / 128.0] * 3, color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name=n) for n in names],
    )
    ml.short_description = "SCRFD-10GF face detector with 5 keypoints, 640x640. InsightFace buffalo_l."
    ml.save(str(dst))

    from PIL import Image
    pixels = np.random.randint(0, 255, (DET_SIZE, DET_SIZE, 3), dtype=np.uint8)
    with torch.no_grad():
        ref = wrapped(torch.from_numpy((pixels.astype(np.float32).transpose(2, 0, 1)[None] - 127.5) / 128.0))
    got = ml.predict({"image": Image.fromarray(pixels)})
    worst = max(float(np.abs(r.numpy().reshape(-1) - got[n].reshape(-1)).max()) for r, n in zip(ref, names))
    print(f"detector: outputs {names}, max |torch - coreml| = {worst:.5f}")
    assert worst < 0.05, "detector conversion drifted"


def main() -> None:
    src, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    convert_embedder(src / "w600k_r50.onnx", out / "FaceEmbedder.mlpackage")
    convert_detector(src / "det_10g.onnx", out / "FaceDetector.mlpackage")


if __name__ == "__main__":
    main()
