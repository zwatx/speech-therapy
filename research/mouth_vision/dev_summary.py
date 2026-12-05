"""Development-only summary of out-of-fold predictions (no test data).

    python -I dev_summary.py <run-dir-with-f0..f3>
"""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
from mouthnet import LABELS
from train import average_precision

d = sys.argv[1]
o = [np.load(f"{d}/f{k}/oof.npz") for k in range(4)]
probs = np.concatenate([x["probs"] for x in o]); t = np.concatenate([x["targets"] for x in o]); m = np.concatenate([x["masks"] for x in o])
res = {}
for k, n in enumerate(LABELS):
    sel = m[:, k] > 0
    res[n] = {"ap": round(average_precision(probs[sel, k], t[sel, k]), 4), "pos": int(t[sel, k].sum()), "n": int(sel.sum())}
res["mean_ap"] = round(float(np.mean([v["ap"] for v in res.values()])), 4)
print(json.dumps(res))
