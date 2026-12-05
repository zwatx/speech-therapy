"""Core ML vs PyTorch parity on held-out crops, plus the synthetic fixture for the Swift test.

    python -I parity.py --ckpt final.pt --mlpackage MouthStateNet.mlpackage --crop-root crops \
        --list test-crops.txt --out parity.json --fixture <package>/Tests/.../Fixtures/synthetic.json

- PyTorch (FP32, CPU) and Core ML (FP16 ML Program, compute units ALL and CPU_ONLY) on the same
  decoded RGB pixels.
- The fixture is a deterministic 128x128 pattern (no face data) with the PyTorch outputs, which
  the Swift test regenerates and runs through the bundled model.
"""

import argparse
import json
import os
import pathlib
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import coremltools as ct  # noqa: E402
import numpy as np  # noqa: E402
import torch  # noqa: E402
from PIL import Image  # noqa: E402

from mouthnet import INPUT_SIDE, LABELS, OUTPUTS, ExportWrapper, MouthStateNet  # noqa: E402


def synthetic() -> np.ndarray:
    y, x = np.mgrid[0:INPUT_SIDE, 0:INPUT_SIDE]
    r = (x * 2) % 256
    g = (y * 2) % 256
    b = (x + y) % 256
    return np.stack([r, g, b], axis=-1).astype(np.uint8)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--ckpt", required=True)
    ap.add_argument("--mlpackage", required=True)
    ap.add_argument("--crop-root", required=True)
    ap.add_argument("--list", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--fixture", required=True)
    a = ap.parse_args()

    net = MouthStateNet(pretrained=False)
    net.load_state_dict(torch.load(a.ckpt, map_location="cpu"))
    wrapper = ExportWrapper(net).eval()
    models = {
        "all": ct.models.MLModel(a.mlpackage, compute_units=ct.ComputeUnit.ALL),
        "cpu": ct.models.MLModel(a.mlpackage, compute_units=ct.ComputeUnit.CPU_ONLY),
    }
    paths = [p for p in pathlib.Path(a.list).read_text().splitlines() if p]
    diffs = {k: [] for k in models}
    agree = {k: [] for k in models}
    for rel in paths:
        img = Image.open(pathlib.Path(a.crop_root) / rel).convert("RGB")
        x = torch.from_numpy(np.asarray(img).copy()).permute(2, 0, 1).unsqueeze(0).float()
        with torch.no_grad():
            pt = wrapper(x).numpy()[0]
        for k, m in models.items():
            cm = np.asarray(m.predict({"image": img})["probabilities"]).reshape(-1)
            diffs[k].append(np.abs(cm - pt))
            agree[k].append((cm >= 0.5) == (pt >= 0.5))
    report = {"n_crops": len(paths), "outputs": OUTPUTS}
    for k in models:
        d = np.stack(diffs[k])
        report[k] = {
            "max_abs_diff": float(d.max()),
            "mean_abs_diff": float(d.mean()),
            "p99_abs_diff": float(np.percentile(d, 99)),
            "per_output_max": {o: float(d[:, i].max()) for i, o in enumerate(OUTPUTS)},
            "decision_agreement_at_0.5": float(np.stack(agree[k]).mean()),
        }
    pathlib.Path(a.out).write_text(json.dumps(report, indent=1))
    print(json.dumps(report, indent=1))

    pattern = synthetic()
    x = torch.from_numpy(pattern).permute(2, 0, 1).unsqueeze(0).float()
    with torch.no_grad():
        pt = wrapper(x).numpy()[0]
    cm = np.asarray(models["all"].predict({"image": Image.fromarray(pattern)})["probabilities"]).reshape(-1)
    fixture = {
        "description": "R=(2x)%256, G=(2y)%256, B=(x+y)%256 with y=0 at the top row; no face data",
        "pytorch": [float(v) for v in pt],
        "coreml_python": [float(v) for v in cm],
        "outputs": OUTPUTS,
    }
    pathlib.Path(a.fixture).write_text(json.dumps(fixture, indent=1) + "\n")
    print("fixture", fixture)


if __name__ == "__main__":
    main()
