"""Average the weights of several checkpoints of one run.

    python -m cadence_model.average OUT_DIR CKPT [CKPT ...]
"""
import json
from pathlib import Path
import shutil
import sys

import torch


def main():
    out, paths = Path(sys.argv[1]), [Path(p) for p in sys.argv[2:]]
    states = [torch.load(p / "model.pt", map_location="cpu", weights_only=True) for p in paths]
    avg = {}
    for k, v in states[0].items():
        avg[k] = sum(s[k].double() for s in states) / len(states) if v.is_floating_point() else v
        avg[k] = avg[k].to(v.dtype)
    out.mkdir(parents=True, exist_ok=True)
    shutil.copy(paths[0] / "config.json", out / "config.json")
    torch.save(avg, out / "model.pt")
    (out / "meta.json").write_text(json.dumps({"averaged": [str(p) for p in paths]}) + "\n")
    print("averaged", len(paths), "->", out)


if __name__ == "__main__":
    main()
