"""Compare Swift Core ML predictions (mouth-vision-tool predict-crops) with PyTorch.

    python -I compare_swift.py <ckpt> <swift.jsonl> <crop-root> <out.json>
"""
import json, os, pathlib, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np, torch
from PIL import Image
from mouthnet import OUTPUTS, ExportWrapper, MouthStateNet

ckpt, swift, root, out = sys.argv[1:5]
net = MouthStateNet(pretrained=False); net.load_state_dict(torch.load(ckpt, map_location="cpu"))
w = ExportWrapper(net).eval()
rows = [json.loads(l) for l in pathlib.Path(swift).read_text().splitlines() if l]
d, agree = [], []
for r in rows:
    img = Image.open(r["path"]).convert("RGB")
    x = torch.from_numpy(np.asarray(img).copy()).permute(2, 0, 1).unsqueeze(0).float()
    with torch.no_grad():
        pt = w(x).numpy()[0]
    s = np.array(r["p"])
    d.append(np.abs(s - pt)); agree.append((s >= 0.5) == (pt >= 0.5))
d = np.stack(d)
rep = {"n_crops": len(rows), "max_abs_diff": float(d.max()), "mean_abs_diff": float(d.mean()),
       "p99_abs_diff": float(np.percentile(d, 99)), "decision_agreement_at_0.5": float(np.stack(agree).mean()),
       "per_output_max": {o: float(d[:, i].max()) for i, o in enumerate(OUTPUTS)}}
pathlib.Path(out).write_text(json.dumps(rep, indent=1)); print(json.dumps(rep, indent=1))
