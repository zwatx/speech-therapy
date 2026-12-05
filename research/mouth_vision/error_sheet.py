"""Contact sheet of test-set errors per label (development aid for RESULTS.md).

    python -I error_sheet.py <eval-dir> <crop-root> <out.png> [--per 6]

For each label: the highest-scoring negatives (false 'seen') and lowest-scoring positives (missed),
captioned with the model probability. Crops are public adult corpus data (Lombard GRID, CC BY 4.0);
keep the output in work/ only.
"""

import argparse
import json
import os
import pathlib
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import numpy as np  # noqa: E402
from PIL import Image, ImageDraw, ImageFont  # noqa: E402

from mouthnet import LABELS  # noqa: E402


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("eval_dir")
    ap.add_argument("crop_root")
    ap.add_argument("out")
    ap.add_argument("--per", type=int, default=6)
    a = ap.parse_args()
    d = np.load(pathlib.Path(a.eval_dir) / "probs-test.npz")
    th = json.loads((pathlib.Path(a.eval_dir) / "thresholds.json").read_text())
    cell, pad, cap = 112, 4, 30
    cols = 2 * a.per
    sheet = Image.new("RGB", (160 + cols * (cell + pad), len(LABELS) * (cell + cap + pad) + 24), "white")
    draw = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial.ttf", 12)
    except OSError:
        font = ImageFont.load_default()
    draw.text((160, 4), f"left: highest-scoring NOT visible (false 'seen' risk) | right: lowest-scoring visible (missed)", fill="black", font=font)
    for r, name in enumerate(LABELS):
        y0 = 24 + r * (cell + cap + pad)
        draw.text((4, y0 + 40), name, fill="black", font=font)
        draw.text((4, y0 + 56), f"seen >= {th[name]['seen']:.2f}", fill="gray", font=font)
        sel = d["masks"][:, r] > 0
        idx = np.where(sel)[0]
        p, y = d["probs"][idx, r], d["targets"][idx, r]
        neg = idx[y == 0][np.argsort(-p[y == 0])][: a.per]
        pos = idx[y == 1][np.argsort(p[y == 1])][: a.per]
        for j, i in enumerate(list(neg) + [None] * (a.per - len(neg)) + list(pos)):
            if i is None:
                continue
            x0 = 160 + j * (cell + pad)
            img = Image.open(pathlib.Path(a.crop_root) / str(d["crops"][i])).convert("RGB").resize((cell, cell))
            sheet.paste(img, (x0, y0))
            draw.text((x0, y0 + cell + 2), f"p={d['probs'][i, r]:.2f} {str(d['crops'][i]).split('/')[0]}", fill="red" if j < a.per else "blue", font=font)
    sheet.save(a.out)


if __name__ == "__main__":
    main()
