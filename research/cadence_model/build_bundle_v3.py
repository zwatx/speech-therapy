"""Assemble a v3 service bundle from a checkpoint, an operating_v3 scorer and calibrated gates.

    python -m cadence_model.build_bundle_v3 OUT_DIR --models CKPT --scorer scorer.json \
        --gates gates.json --version cadence-phone-v3-YYYYMMDD [--note text]
"""
import argparse
import json
import os
from pathlib import Path


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out", type=Path)
    ap.add_argument("--models", required=True)
    ap.add_argument("--scorer", type=Path, required=True)
    ap.add_argument("--gates", type=Path, required=True)
    ap.add_argument("--version", required=True)
    ap.add_argument("--note", default="")
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    scorer = json.loads(a.scorer.read_text())
    scorer["version"] = a.version
    (a.out / "scorer.json").write_text(json.dumps(scorer, indent=2) + "\n")
    (a.out / "gates.json").write_text(a.gates.read_text())
    rel = [os.path.relpath(Path(p).resolve(), a.out.resolve()) for p in a.models.split(",")]
    meta = {"model_version": a.version, "models": rel, "note": a.note,
            "scorer_source": str(a.scorer), "gates_source": str(a.gates)}
    (a.out / "bundle.json").write_text(json.dumps(meta, indent=2) + "\n")
    print(json.dumps(meta, indent=1))


if __name__ == "__main__":
    main()
