"""RTMPose (Halpe-26, 256x192, SimCC) ONNX -> Core ML, with an ONNX parity gate.

    uv run --group rtmpose python -m poseml.convert.rtmpose_to_coreml --size m

Downloads the official OpenMMLab ONNX export (Apache-2.0) into models/rtmpose/, bakes the
ImageNet normalization into the graph (so Swift hands the model a raw CVPixelBuffer), fixes
the batch to 1, and writes models/coreml/rtmpose_<size>.mlpackage (fp16, ANE).

Outputs: simcc_x [1, 26, 384], simcc_y [1, 26, 512] — per-joint 1-D classification over
half-pixel bins. Decode (argmax + sub-bin refinement) lives in Swift: SimCC.swift.
"""

from __future__ import annotations

import argparse
import io
import urllib.request
import zipfile
from pathlib import Path

import coremltools as ct
import numpy as np
import onnx
import onnx2torch
import torch
from onnx import numpy_helper
from onnx.reference import ReferenceEvaluator
from PIL import Image
from torch import nn

from poseml.models_manifest import COREML_DIR

BASE = "https://download.openmmlab.com/mmpose/v1/projects/rtmposev1/onnx_sdk/"
STEM = "rtmpose-{}_simcc-body7_pt-body7-halpe26_700e-256x192-{}_20230605"
HASHES = {"t": "6020f8a6", "s": "7f134165", "m": "4d3e73dd"}
RTM_DIR = COREML_DIR.parent / "rtmpose"
MEAN = (123.675, 116.28, 103.53)
STD = (58.395, 57.12, 57.375)
H, W = 256, 192


def fetch(size: str) -> Path:
    path = RTM_DIR / f"rtmpose_{size}.onnx"
    if not path.exists():
        url = BASE + STEM.format(size, HASHES[size]) + ".zip"
        print(f"downloading {url}")
        with urllib.request.urlopen(url) as r:
            z = zipfile.ZipFile(io.BytesIO(r.read()))
        member = next(n for n in z.namelist() if n.endswith("end2end.onnx"))
        RTM_DIR.mkdir(parents=True, exist_ok=True)
        path.write_bytes(z.read(member))
    return path


class AneSiLU(nn.Module):
    """SiLU as 0.5*x*(1 + tanh(x/2)) — identical maths, far more accurate on the ANE.

    The Neural Engine approximates sigmoid, and x*sigmoid(x) multiplies that error by |x|.
    Measured on COCO people: mean keypoint error vs fp32 drops from 0.84 to 0.37 bins, and
    PCK on the ANE then matches the GPU. (F.silu lowers to the same bad path; clamped or
    exp-based rewrites were worse.)
    """

    def forward(self, x):
        return 0.5 * x * (1 + torch.tanh(0.5 * x))


def replace_silu(gm: torch.fx.GraphModule) -> int:
    """Rewrite every Mul(x, Sigmoid(x)) as AneSiLU(x). Returns how many were replaced."""
    mods = dict(gm.named_modules())
    count = 0
    for node in list(gm.graph.nodes):
        if node.op != "call_module" or type(mods[node.target]).__name__ != "Sigmoid":
            continue
        x = node.args[0]
        for user in list(node.users):
            if user.op == "call_module" and set(user.args) == {x, node} and "Binary" in type(
                    mods[user.target]).__name__:
                name = f"ane_silu_{count}"
                gm.add_submodule(name, AneSiLU())
                with gm.graph.inserting_before(user):
                    new = gm.graph.call_module(name, (x,))
                user.replace_all_uses_with(new)
                gm.graph.erase_node(user)
                count += 1
        if not node.users:
            gm.graph.erase_node(node)
    gm.graph.lint()
    gm.recompile()
    return count


class Normalized(nn.Module):
    def __init__(self, core: nn.Module):
        super().__init__()
        self.core = core
        self.register_buffer("mean", torch.tensor(MEAN).view(1, 3, 1, 1))
        self.register_buffer("inv_std", 1.0 / torch.tensor(STD).view(1, 3, 1, 1))

    def forward(self, image):
        x, y = self.core((image - self.mean) * self.inv_std)
        return x, y


def load_onnx(path: Path) -> onnx.ModelProto:
    """Load and make static: batch 1, constant reshape, no dangling optional inputs."""
    model = onnx.load(str(path))
    g = model.graph
    g.input[0].type.tensor_type.shape.dim[0].dim_value = 1
    for node in g.node:
        while node.input and node.input[-1] == "":  # onnx2torch rejects Clip(x, min, "")
            node.input.pop()
        if node.op_type == "Reshape":  # [batch, 26, h, w] -> [batch, 26, h*w]
            node.input[1] = "static_shape"
    g.initializer.append(numpy_helper.from_array(np.array([1, 26, -1]), "static_shape"))
    needed = {o.name for o in g.output}
    kept = []
    for node in reversed(g.node):  # drop the now-dead Shape/Slice/Concat chain
        if needed & set(node.output):
            kept.append(node)
            needed |= set(node.input)
    del g.node[:]
    g.node.extend(reversed(kept))
    return model


def convert(size: str, out: Path) -> None:
    model = load_onnx(fetch(size))
    core = onnx2torch.convert(model)
    replaced = replace_silu(core)
    assert replaced > 0, "no SiLU found — did the ONNX export change?"
    net = Normalized(core).eval()
    example = torch.rand(1, 3, H, W) * 255
    with torch.no_grad():
        traced = torch.jit.trace(net, example, check_trace=False)
    ml = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=(1, 3, H, W), color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name="simcc_x"), ct.TensorType(name="simcc_y")],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS17,
    )
    ml.short_description = f"RTMPose-{size} Halpe-26 256x192 (OpenMMLab, Apache-2.0)."
    ml.save(str(out))

    # Parity: same smooth random image through the ONNX reference and the saved Core ML model.
    rng = np.random.default_rng(0)
    small = Image.fromarray(rng.integers(0, 255, (16, 12, 3), dtype=np.uint8), "RGB")
    img = small.resize((W, H), Image.BICUBIC)
    chw = np.asarray(img, dtype=np.float32).transpose(2, 0, 1)[None]
    feed = (chw - np.array(MEAN, np.float32).reshape(1, 3, 1, 1)) / np.array(
        STD, np.float32).reshape(1, 3, 1, 1)
    ref = ReferenceEvaluator(model).run(None, {"input": feed.astype(np.float32)})
    # Gate on CPU+GPU: that isolates graph translation from the ANE's activation
    # approximations, which are judged on real images by `posebench coco`.
    gpu = ct.models.MLModel(str(out), compute_units=ct.ComputeUnit.CPU_AND_GPU)
    got = gpu.predict({"image": img})
    for name, r in zip(("simcc_x", "simcc_y"), ref, strict=True):
        err = float(np.abs(r - got[name]).max())
        print(f"  {name}: max|err| {err:.4f} (range {np.ptp(r):.3f})")
        assert err < 0.05 * float(np.ptp(r)), f"{name} parity failed"
    print(f"saved {out}")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--size", choices=tuple(HASHES), default="m")
    ap.add_argument("--out", help="output path (default models/coreml/rtmpose_<size>.mlpackage)")
    a = ap.parse_args()
    convert(a.size, Path(a.out) if a.out else COREML_DIR / f"rtmpose_{a.size}.mlpackage")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
