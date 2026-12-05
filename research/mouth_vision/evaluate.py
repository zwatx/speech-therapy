"""Evaluate MouthStateNet on the hand-labelled, talker-disjoint sets.

Thresholds are chosen on talker-grouped out-of-fold predictions over the train+val talkers
(the val split alone has too few positives for the rare labels), then applied to TEST (also scored in a preliminary run):
- `seen`: lowest threshold whose val precision is >= SEEN_PRECISION (else the max-F1 threshold,
  flagged), so "we can see X" is rarely wrong;
- `not_seen`: highest threshold below which at most NOT_SEEN_MISS of val positives fall.
Between the two the reading is "unsure".

    python -I evaluate.py --ckpt final/last.pt --oof f0/oof.npz f1/oof.npz ... \
        --labels all-labels.tsv --frames frames.tsv --crop-root crops --out eval-dir

Writes metrics.json, metrics.md, thresholds.json and per-crop probabilities.
"""

import argparse
import json
import math
import os
import pathlib
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import numpy as np  # noqa: E402
import torch  # noqa: E402
from torch.utils.data import DataLoader  # noqa: E402

from mouthnet import LABELS, MouthStateNet, parse_code  # noqa: E402
from train import Crops, average_precision, read_tsv  # noqa: E402

SEEN_PRECISION = 0.90
NOT_SEEN_MISS = 0.05
BOOT = 1000


def roc_auc(s: np.ndarray, y: np.ndarray) -> float:
    pos, neg = s[y == 1], s[y == 0]
    if len(pos) == 0 or len(neg) == 0:
        return float("nan")
    order = np.argsort(np.concatenate([pos, neg]))
    ranks = np.empty(len(order))
    ranks[order] = np.arange(1, len(order) + 1)
    return float((ranks[: len(pos)].sum() - len(pos) * (len(pos) + 1) / 2) / (len(pos) * len(neg)))


def choose_thresholds(s: np.ndarray, y: np.ndarray) -> dict:
    cands = np.unique(np.concatenate([s, [0.0, 1.0]]))
    seen, fallback = None, False
    for t in cands:
        pred = s >= t
        if pred.sum() >= 5 and y[pred].mean() >= SEEN_PRECISION:
            seen = float(t)
            break
    if seen is None:
        best_f1, best_t = -1.0, 0.5
        for t in cands:
            pred = s >= t
            tp = (pred & (y == 1)).sum()
            f1 = 2 * tp / max(1, pred.sum() + (y == 1).sum())
            if f1 > best_f1:
                best_f1, best_t = f1, float(t)
        seen, fallback = best_t, True
    pos = np.sort(s[y == 1])
    not_seen = float(pos[int(math.floor(NOT_SEEN_MISS * len(pos)))]) if len(pos) else 0.0
    not_seen = min(not_seen, seen)
    # Readings use p <= not_seen; nudge just below the boundary score so that score itself is "unsure".
    not_seen = float(np.nextafter(not_seen, 0))
    return {"seen": seen, "not_seen": max(0.0, not_seen), "seen_is_max_f1_fallback": fallback}


def at_threshold(s, y, th) -> dict:
    seen = s >= th["seen"]
    notseen = s <= th["not_seen"]
    tp = int((seen & (y == 1)).sum())
    return {
        "n": int(len(y)),
        "positives": int(y.sum()),
        "seen_precision": tp / max(1, int(seen.sum())) if seen.sum() else float("nan"),
        "seen_recall": tp / max(1, int(y.sum())) if y.sum() else float("nan"),
        "seen_rate": float(seen.mean()),
        "not_seen_rate": float(notseen.mean()),
        "unsure_rate": float(1 - seen.mean() - notseen.mean()),
        # How often "not seen" is said when it was actually visible.
        "not_seen_miss_rate": float(y[notseen].mean()) if notseen.sum() else float("nan"),
        "precision_at_0.5": float(y[s >= 0.5].mean()) if (s >= 0.5).sum() else float("nan"),
        "recall_at_0.5": float((s[y == 1] >= 0.5).mean()) if y.sum() else float("nan"),
    }


def talker_bootstrap(s, y, talkers, th, rng) -> dict:
    uniq = sorted(set(talkers))
    idx = {t: np.where(talkers == t)[0] for t in uniq}
    prec, rec, ap = [], [], []
    for _ in range(BOOT):
        sel = np.concatenate([idx[t] for t in rng.choice(uniq, size=len(uniq), replace=True)])
        ss, yy = s[sel], y[sel]
        seen = ss >= th["seen"]
        if seen.sum():
            prec.append(yy[seen].mean())
        if yy.sum():
            rec.append((ss[yy == 1] >= th["seen"]).mean())
            a = average_precision(ss, yy)
            if not math.isnan(a):
                ap.append(a)

    def ci(v):
        return [float(np.percentile(v, 2.5)), float(np.percentile(v, 97.5))] if v else [float("nan")] * 2

    return {"seen_precision_ci95": ci(prec), "seen_recall_ci95": ci(rec), "ap_ci95": ci(ap)}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--ckpt", required=True, help="final model (trained on all train+val talkers)")
    ap.add_argument("--oof", nargs="+", required=True, help="out-of-fold oof.npz files (threshold selection)")
    ap.add_argument("--labels", required=True)
    ap.add_argument("--frames", required=True)
    ap.add_argument("--crop-root", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--workers", type=int, default=4)
    a = ap.parse_args()
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    torch.set_num_threads(8)

    # Development predictions: talker-grouped out-of-fold over train+val talkers.
    oofs = [np.load(f) for f in a.oof]
    dev = {k: np.concatenate([o[k] for o in oofs]) for k in ("crops", "probs", "targets", "masks")}
    dev["talkers"] = np.array([c.split("/")[0] for c in dev["crops"]])
    assert len(set(dev["crops"])) == len(dev["crops"]), "a crop appears in two folds"

    rows = [r for r in read_tsv(a.labels) if r["split"] == "test"]
    frames = {r["crop"]: r for r in read_tsv(a.frames)}
    assert not set(dev["talkers"]) & {r["crop"].split("/")[0] for r in rows}, "test talker in development folds"
    net = MouthStateNet(pretrained=False)
    net.load_state_dict(torch.load(a.ckpt, map_location="cpu"))
    net.eval()
    items = []
    for r in rows:
        t, m, mv = parse_code(r["code"])
        items.append((r["crop"], -1, t, m, mv))
    loader = DataLoader(Crops(a.crop_root, items, False, 0), batch_size=128, num_workers=a.workers)
    probs = []
    with torch.no_grad():
        for x, *_ in loader:
            probs.append(torch.sigmoid(net(x)[0]).numpy())
    test = {
        "crops": np.array([r["crop"] for r in rows]),
        "talkers": np.array([r["crop"].split("/")[0] for r in rows]),
        "probs": np.concatenate(probs),
        "targets": np.array([i[2] for i in items]),
        "masks": np.array([i[3] for i in items]),
    }
    np.savez(out / "probs-test.npz", **test)

    rng = np.random.default_rng(20261204)
    thresholds = {}
    metrics = {"seen_precision_target": SEEN_PRECISION, "not_seen_miss_target": NOT_SEEN_MISS,
               "threshold_source": "talker-grouped out-of-fold predictions over train+val talkers",
               "dev_talkers": len(set(dev["talkers"])), "test_talkers": len(set(test["talkers"]))}
    for k, name in enumerate(LABELS):
        dsel = dev["masks"][:, k] > 0
        tsel = test["masks"][:, k] > 0
        ds, dy = dev["probs"][dsel, k], dev["targets"][dsel, k]
        th = choose_thresholds(ds, dy)
        thresholds[name] = th
        s, y = test["probs"][tsel, k], test["targets"][tsel, k]
        m = {"thresholds": th, "test_ap": average_precision(s, y), "test_auc": roc_auc(s, y),
             "dev_oof_ap": average_precision(ds, dy), "dev_positives": int(dy.sum()), "dev_n": int(len(dy)),
             "test_talkers_with_label": len(set(test["talkers"][tsel])),
             "test_talkers_with_positive": len(set(test["talkers"][tsel][y == 1]))}
        m.update(at_threshold(s, y, th))
        m.update(talker_bootstrap(s, y, test["talkers"][tsel], th, rng))
        metrics[name] = m

    mv = test["probs"][:, len(LABELS)]
    metrics["mouth_visible_on_clear_test_crops"] = {"mean": float(mv.mean()), "frac_below_0.5": float((mv < 0.5).mean())}

    # Geometry-only baselines on test (no thresholds needed for AP/AUC).
    baselines = {}
    for name, feat, sign in [("lips_closed", "aperture", -1), ("lips_rounded", "roundingProxy", 1),
                             ("lips_rounded", "lipSpread", -1), ("teeth_upper_visible", "aperture", 1),
                             ("tongue_visible", "innerArea", 1)]:
        k = LABELS.index(name)
        sel = test["masks"][:, k] > 0
        vals = np.array([float(frames[c][feat]) if frames.get(c, {}).get(feat, "NA") != "NA" else np.nan
                         for c in test["crops"][sel]])
        ok = ~np.isnan(vals)
        bs, by = sign * vals[ok], test["targets"][sel, k][ok]
        baselines[f"{name} ~ {'-' if sign < 0 else ''}{feat}"] = {"test_ap": average_precision(bs, by), "test_auc": roc_auc(bs, by)}
    metrics["geometry_baselines"] = baselines

    (out / "thresholds.json").write_text(json.dumps(thresholds, indent=1))
    (out / "metrics.json").write_text(json.dumps(metrics, indent=1))
    f = lambda x: "n/a" if x is None or (isinstance(x, float) and math.isnan(x)) else f"{x:.2f}"
    lines = ["| Label | Test pos / n (talkers w/ pos) | AP [95% CI] | AUC | 'Seen' threshold | Precision when 'seen' [95% CI] | Recall of 'seen' [95% CI] | 'Not seen' but visible | Unsure rate | Dev OOF AP (pos) |",
             "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
    for name in LABELS:
        m = metrics[name]
        lines.append(
            f"| `{name}` | {m['positives']} / {m['n']} ({m['test_talkers_with_positive']}) | {f(m['test_ap'])} [{f(m['ap_ci95'][0])}–{f(m['ap_ci95'][1])}] | {f(m['test_auc'])} | "
            f"{m['thresholds']['seen']:.2f}{' (F1)' if m['thresholds']['seen_is_max_f1_fallback'] else ''} | "
            f"{f(m['seen_precision'])} [{f(m['seen_precision_ci95'][0])}–{f(m['seen_precision_ci95'][1])}] | "
            f"{f(m['seen_recall'])} [{f(m['seen_recall_ci95'][0])}–{f(m['seen_recall_ci95'][1])}] | "
            f"{f(m['not_seen_miss_rate'])} | {f(m['unsure_rate'])} | {f(m['dev_oof_ap'])} ({m['dev_positives']}) |")
    (out / "metrics.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))
    print(json.dumps(baselines, indent=1))
    print(json.dumps(metrics["mouth_visible_on_clear_test_crops"]))


if __name__ == "__main__":
    main()
