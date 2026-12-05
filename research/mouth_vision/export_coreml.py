"""Export MouthStateNet to Core ML (ML Program, FP16) and write the package metadata JSON.

    python -I export_coreml.py --ckpt best.pt --thresholds thresholds.json --out-dir <dir> --version <v>

Writes <dir>/MouthStateNet.mlpackage, <dir>/MouthStateNet.mlmodelc (compiled with
`xcrun coremlcompiler`), and <dir>/MouthStateNet.json.
"""

import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import coremltools as ct  # noqa: E402
import torch  # noqa: E402

from mouthnet import INPUT_SIDE, OUTPUTS, ExportWrapper, MouthStateNet  # noqa: E402


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--ckpt", required=True)
    ap.add_argument("--thresholds", required=True)
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--version", required=True)
    ap.add_argument("--recommended", default="", help="comma-separated exploratory adult labels (research only)")
    a = ap.parse_args()
    out = pathlib.Path(a.out_dir)
    out.mkdir(parents=True, exist_ok=True)

    net = MouthStateNet(pretrained=False)
    net.load_state_dict(torch.load(a.ckpt, map_location="cpu"))
    wrapper = ExportWrapper(net).eval()
    example = torch.rand(1, 3, INPUT_SIDE, INPUT_SIDE) * 255
    traced = torch.jit.trace(wrapper, example)
    model = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=(1, 3, INPUT_SIDE, INPUT_SIDE), color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name="probabilities")],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS18,
    )
    model.short_description = (
        "Cadence mouth-state model: visible teeth/tongue/lip states on a 128x128 eye-aligned mouth crop. "
        "Research model trained on adult speakers only (Lombard GRID, CC BY 4.0); not validated for children."
    )
    model.author = "Cadence (non-commercial research)"
    notice = (pathlib.Path(__file__).resolve().parents[2] / "packages/cadence-mouth-vision"
              / "Sources/CadenceMouthVision/Resources/ATTRIBUTION.txt")
    model.license = notice.read_text()
    shutil.copyfile(notice, out / "ATTRIBUTION.txt")
    model.version = a.version
    model.input_description["image"] = "Eye-aligned mouth crop, RGB, 128x128 (see MouthCropRegion)."
    model.output_description["probabilities"] = "Sigmoid probabilities: " + ", ".join(OUTPUTS)
    pkg = out / "MouthStateNet.mlpackage"
    if pkg.exists():
        shutil.rmtree(pkg)
    model.save(str(pkg))
    compiled = out / "MouthStateNet.mlmodelc"
    if compiled.exists():
        shutil.rmtree(compiled)
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(pkg), str(out)], check=True, capture_output=True)

    thresholds = json.loads(pathlib.Path(a.thresholds).read_text())
    info = {
        "version": a.version,
        "input_name": "image",
        "output_name": "probabilities",
        "input_side": INPUT_SIDE,
        "outputs": OUTPUTS,
        "thresholds": {k: {"seen": v["seen"], "not_seen": v["not_seen"]} for k, v in thresholds.items()},
        "attribution": model.license,
        "recommended_for_display": [],
        "exploratory_adult_labels": [x for x in a.recommended.split(",") if x],
        "display_rule": "Exploratory adult screen on reused test talkers: >=20 positives from >=3 talkers; precision >=0.85 with lower 95% talker bound >=0.70; recall >=0.30. Preliminary scoring preceded recording of the rule.",
    }
    (out / "MouthStateNet.json").write_text(json.dumps(info, indent=1) + "\n")
    size = sum(f.stat().st_size for f in compiled.rglob("*") if f.is_file())
    print(f"compiled model {size / 1e6:.2f} MB at {compiled}")


if __name__ == "__main__":
    main()
