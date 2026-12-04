"""MDD features on the synthetic mispronunciation set (classifier training / diagnostic only).

    python -m cadence_model.synth MODEL OUT.jsonl [--max-clips N]
"""
import argparse
import json
from pathlib import Path
import random

import numpy as np
from scipy.io import wavfile

from .phones import normalize_arpabet
from .score import free_decode, gop_features

SYNTH = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/synth"
LABEL = {"correct": "correct", "substitution": "substitution", "omission": "deletion"}


def main():
    from .infer import load_models, logprobs
    ap = argparse.ArgumentParser()
    ap.add_argument("model"); ap.add_argument("out", type=Path)
    ap.add_argument("--max-clips", type=int, default=0)
    a = ap.parse_args()
    rows = [json.loads(l) for l in (SYNTH / "out/full/manifest_recommended.jsonl").read_text().splitlines()]
    if a.max_clips and len(rows) > a.max_clips:
        rows = random.Random(13).sample(rows, a.max_clips)
    models = load_models(a.model)
    with a.out.open("w") as stream:
        for k in range(0, len(rows), 256):
            chunk = rows[k:k + 256]
            xs = []
            for r in chunk:
                rate, x = wavfile.read(SYNTH / r["path"])
                assert rate == 16000
                xs.append(x.astype(np.float32) / 32768 if x.dtype == np.int16 else x.astype(np.float32))
            for r, lp in zip(chunk, logprobs(models, xs)):
                canon = [normalize_arpabet(p) for p in r["canonical"]]
                targets = r["targets"]
                feats, _, _ = gop_features(lp, canon, [t["index"] for t in targets], [0] * len(canon))
                free, _ = free_decode(lp, canon)
                voice = r["voice"].split("*")[0].split("+")[0]
                for t, f in zip(targets, feats):
                    fd = free[t["index"]]
                    stream.write(json.dumps({
                        "id": r["clip_id"], "speaker": f"synth:{voice}", "voice": r["voice"], "task": "synth",
                        "function_word": False, "simulated": False, "synthetic": True,
                        "label": LABEL[t["verdict"]], "heard": t["produced"], "pattern": t.get("pattern"),
                        "error_tier": r.get("error_tier"), "free_label": fd["label"], "free_heard": fd["heard"],
                        "free_conf": fd["confidence"], **f}, default=float) + "\n")
            print(k + len(chunk), flush=True)


if __name__ == "__main__":
    main()
