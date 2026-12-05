"""Do the landmark geometry measures move the expected way across phone classes?

    python -I geometry_check.py <frames.tsv> <out.json>

Test talkers only, phone-centre frames (middle 40% of phones ≥ 3 frames long). Each measure is
centred on the talker's median over silence frames (a stand-in for per-child rest calibration).
Reports AUC for the expected contrast, per talker and pooled. Weak labels come from the forced
alignment of the prompt, so this checks direction, not accuracy.
"""

import collections
import json
import pathlib
import sys

import numpy as np

CONTRASTS = [
    ("lipSpread", "spread", "rounded", "lip spread: spread vowels/s/z > rounded uw/ow/w"),
    ("roundingProxy", "rounded", "spread", "rounding proxy: rounded > spread"),
    ("aperture", "open", "bilabial", "aperture: open vowels > p/b/m"),
    ("chinDrop", "open", "spread", "chin drop: open vowels > spread"),
    ("innerArea", "open", "bilabial", "inner area: open vowels > p/b/m"),
]


def auc(pos: np.ndarray, neg: np.ndarray) -> float:
    if len(pos) == 0 or len(neg) == 0:
        return float("nan")
    allv = np.concatenate([pos, neg])
    ranks = allv.argsort().argsort() + 1.0
    return float((ranks[: len(pos)].sum() - len(pos) * (len(pos) + 1) / 2) / (len(pos) * len(neg)))


def main() -> None:
    lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
    head = lines[0].split("\t")
    by_talker = collections.defaultdict(list)
    for l in lines[1:]:
        r = dict(zip(head, l.split("\t")))
        if r["split"] != "test" or r["visibility"] not in ("clear", "geometry_only") or r["viseme"] == "NA":
            continue
        by_talker[r["talker"]].append(r)
    out = {}
    for feat, a, b, desc in CONTRASTS:
        pooled_pos, pooled_neg, per = [], [], {}
        for t, rows in by_talker.items():
            rest = [float(r[feat]) for r in rows if r["viseme"] == "sil" and r[feat] != "NA"]
            if len(rest) < 5:
                continue
            base = float(np.median(rest))
            def vals(cls):
                return np.array([float(r[feat]) - base for r in rows if r["viseme"] == cls and r[feat] != "NA"
                                 and (float(r["phone_dur"]) < 0.125 or 0.3 <= float(r["phone_pos"]) <= 0.7)])
            p, n = vals(a), vals(b)
            per[t] = round(auc(p, n), 3)
            pooled_pos.append(p)
            pooled_neg.append(n)
        pp, nn = np.concatenate(pooled_pos), np.concatenate(pooled_neg)
        out[desc] = {"pooled_auc": round(auc(pp, nn), 3), "n_pos": int(len(pp)), "n_neg": int(len(nn)),
                     "per_talker_auc": per, "min_talker_auc": min(per.values())}
    pathlib.Path(sys.argv[2]).write_text(json.dumps(out, indent=1))
    for k, v in out.items():
        print(f"{k}: pooled AUC {v['pooled_auc']} (n {v['n_pos']}/{v['n_neg']}), worst talker {v['min_talker_auc']}")


if __name__ == "__main__":
    main()
