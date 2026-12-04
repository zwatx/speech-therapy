"""DEV PER of a fixed-length Core ML export vs the PyTorch model on the same clips (<= length).

    .venv-coreml/bin/python -m cadence_model.coreml_dev_parity MODEL.mlpackage SECONDS UNIT TORCH_HYPS.json OUT.json
"""
import datetime
import json
from pathlib import Path
import sys
import time

import numpy as np

from .decode import per
from .jibo import load_audio, load_manifest
from .phones import ID_TO_PHONE

WS = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model"


def main():
    import coremltools as ct
    path, seconds, unit, torch_hyps, out = sys.argv[1], float(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
    units = {"cpu_only": ct.ComputeUnit.CPU_ONLY, "cpu_and_gpu": ct.ComputeUnit.CPU_AND_GPU,
             "cpu_and_ne": ct.ComputeUnit.CPU_AND_NE}
    n = int(seconds * 16000)
    rows = [r for r in load_manifest(WS / "cache/dev.jsonl")]
    audio = load_audio(WS / "cache/dev-audio.npz")
    rows = [r for r in rows if len(audio[r["id"]]) <= n]
    with (WS / "eval/dev-looks.jsonl").open("a") as f:
        f.write(json.dumps({"time": datetime.datetime.now().isoformat(timespec="seconds"), "model": path,
                            "view": "clean", "purpose": "coreml parity"}) + "\n")
    m = ct.models.MLModel(path, compute_units=units[unit])
    name = m.get_spec().description.input[0].name
    oname = m.get_spec().description.output[0].name
    hyps_ml, times = [], []
    for r in rows:
        x = audio[r["id"]]
        x = (x - x.mean()) / np.sqrt(x.var() + 1e-7)
        buf = np.zeros((1, n), np.float32); buf[0, :len(x)] = x
        t0 = time.time()
        lp = m.predict({name: buf})[oname][0]
        times.append(time.time() - t0)
        frames = (len(x) - 400) // 320 + 1
        seq, last = [], 0
        for t in lp[:frames].argmax(-1):
            t = int(t)
            if t and t != last:
                seq.append(ID_TO_PHONE[t])
            last = t
        hyps_ml.append(seq)
    th = json.loads(Path(torch_hyps).read_text())
    refs = [r["phones"] for r in rows]
    res = {"model": path, "unit": unit, "clips": len(rows), "per_coreml": round(per(refs, hyps_ml), 4),
           "per_torch_same_clips": round(per(refs, [th[r["id"]]["phones"] for r in rows]), 4),
           "median_ms": round(float(np.median(times)) * 1000, 1)}
    Path(out).write_text(json.dumps(res, indent=2) + "\n")
    print(json.dumps(res))


if __name__ == "__main__":
    main()
