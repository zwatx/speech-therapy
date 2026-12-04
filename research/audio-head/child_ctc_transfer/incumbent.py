"""Verify the incumbent's saved JIBO DEV hypotheses against its frozen checkpoint."""
import argparse
import json
from pathlib import Path

import torch

from mdd_v1.stage_c import create_model, frame_path
from mdd_v1.train_ctc import predict
from .data import STAGE_C, check_disjoint, load_split, sha256, write_json
from .freeze import verified_lock

STAGE_C_SHA256 = "612513384672d73dead3bde2c43b2cc3d19a3189f33ef0a22c1269011578a443"
STAGE_C_PREDICTIONS = STAGE_C / "dev-predictions.json"


def replay(lock, output, device):
    verified_lock(lock)
    weights = STAGE_C / "best.pt"
    if sha256(weights) != STAGE_C_SHA256:
        raise ValueError("Incumbent weights differ from the October declaration")
    dev = load_split("dev")
    check_disjoint(load_split("train"), dev)
    saved = json.loads(STAGE_C_PREDICTIONS.read_text())
    if saved.keys() != {clip.id for clip in dev}:
        raise ValueError("Incumbent hypotheses do not cover exactly JIBO DEV")
    model, backbone = create_model(device)
    del backbone
    checkpoint = torch.load(weights, map_location="cpu", weights_only=True)
    if checkpoint["epoch"] != 8:
        raise ValueError("Unexpected incumbent epoch")
    model.load_state_dict(checkpoint["state"])
    model.eval()
    rows = [{"id": clip.id, "source": "jibo"} for clip in dev]
    frames, hashes = {}, {}
    for clip, row in zip(dev, rows, strict=True):
        path = frame_path(row)
        hashes[clip.id] = sha256(path)
        feature = torch.load(path, weights_only=True, map_location="cpu")
        if feature.shape != (clip.frames, 1024) or not torch.isfinite(feature).all():
            raise ValueError("Unexpected legacy feature tensor")
        frames[clip.id] = feature
    predictions = predict(model, rows, frames, device)
    if predictions != saved:
        mismatches = sum(predictions[key] != saved.get(key) for key in predictions)
        raise ValueError(f"Stage C prediction replay differs on {mismatches}/{len(dev)} clips")
    write_json(output, {
        "lock_sha256": sha256(lock), "checkpoint_sha256": STAGE_C_SHA256,
        "predictions_sha256": sha256(STAGE_C_PREDICTIONS), "device": device,
        "exact_predictions": len(dev), "legacy_dev_feature_hashes": hashes,
    })


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lock", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--device", choices=("cpu", "mps"), default="mps")
    args = parser.parse_args()
    if args.output.exists():
        raise FileExistsError(args.output)
    torch.set_num_threads(4 if args.device == "cpu" else 2)
    torch.set_num_interop_threads(1)
    replay(args.lock, args.output, args.device)
