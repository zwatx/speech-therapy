"""Mispronunciation-detection benchmark on JIBO (inner = fit/threshold, dev = report).

    python -m cadence_model.mdd features LOGPROBS.npz SPLIT OUT.jsonl [--simulate]
    python -m cadence_model.mdd evaluate INNER_FEATS.jsonl DEV_FEATS.jsonl OUT_DIR

Targets: consonants of the CMUdict canonical pronunciation (variant closest to the
transcript), in clips with no OOV words and no inexact-transcription flag. Truth comes
from aligning canonical vs the expert actual-phone transcript. Primary subset: content
words (function-word consonants reported separately).
"""
import argparse
from collections import Counter
import json
from pathlib import Path
import random

import numpy as np

from .jibo import load_manifest
from .phones import CONSONANTS, PHONES, VOWELS, same_phone, pattern
from .score import free_decode, gop_features

CACHE = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model/cache"

# (prompted, produced) pairs used to simulate errors: the child said `produced` correctly,
# we pretend the prompt was `prompted`.
SIM_PAIRS = [("R", "W"), ("L", "W"), ("R", "L"), ("K", "T"), ("G", "D"), ("NG", "N"), ("S", "TH"),
             ("Z", "DH"), ("TH", "F"), ("DH", "V"), ("S", "T"), ("Z", "D"), ("F", "P"), ("V", "B"),
             ("SH", "S"), ("CH", "T"), ("JH", "D"), ("CH", "SH"), ("TH", "T"), ("DH", "D"),
             ("SH", "T"), ("Z", "S"), ("V", "F"), ("K", "G"), ("T", "K"), ("D", "G"), ("Y", "L"),
             ("L", "Y"), ("S", "SH"), ("P", "B"), ("B", "P"), ("T", "D"), ("D", "T")]
BY_PRODUCED = {}
for prompted, produced in SIM_PAIRS:
    BY_PRODUCED.setdefault(produced, []).append(prompted)


def load_lp(path):
    with np.load(path) as data:
        return {k.replace("__", ":"): data[k].astype(np.float32) for k in data.files}


def eligible(row):
    return row.get("canonical") and not row.get("inexact")


def build_features(lp_path, split, simulate=False, seed=7):
    rows = load_manifest(CACHE / f"{split}.jsonl")
    lps = load_lp(lp_path)
    rng = random.Random(seed)
    out = []
    for row in rows:
        if not eligible(row):
            continue
        lp = lps[row["id"]]
        canon = row["canonical"]
        targets = row["targets"]
        idx = [t["index"] for t in targets]
        feats, _, _ = gop_features(lp, canon, idx, row["owners"])
        free, _ = free_decode(lp, canon)
        for t, f in zip(targets, feats):
            fd = free[t["index"]]
            out.append({"id": row["id"], "speaker": row["speaker"], "task": row["task"],
                        "function_word": t["function_word"], "label": t["label"], "heard": t["heard"],
                        "simulated": False, "free_label": fd["label"], "free_heard": fd["heard"],
                        "free_conf": fd["confidence"], **f})
        if simulate:
            for t in targets:
                if t["label"] != "correct" or t["phone"] not in BY_PRODUCED or t["function_word"]:
                    continue
                if rng.random() > 0.5:
                    continue
                prompted = rng.choice(BY_PRODUCED[t["phone"]])
                fake = list(canon)
                fake[t["index"]] = prompted
                f, = gop_features(lp, fake, [t["index"]], row["owners"])[0]
                fd = free_decode(lp, fake)[0][t["index"]]
                out.append({"id": row["id"], "speaker": row["speaker"], "task": row["task"],
                            "function_word": False, "label": "substitution", "heard": t["phone"],
                            "simulated": True, "free_label": fd["label"], "free_heard": fd["heard"],
                            "free_conf": fd["confidence"], **f})
    return out


# ---------------------------------------------------------------- evaluation
NUMERIC = ["log_post_correct", "gop_sub", "gop_del", "best_alt_share", "best_alt_gap", "lpp",
           "max_post", "max_comp_post", "seg_frames", "ll_can_per_frame", "match_gap", "norm_edit",
           "n_phones"]
POS = ["initial", "medial", "final"]


def matrix(rows):
    X = []
    for r in rows:
        v = [float(np.clip(r[k], -100, 100)) if np.isfinite(r[k]) else -100.0 for k in NUMERIC]
        v += [r["phone"] == c for c in CONSONANTS]
        v += [r["word_pos"] == p for p in POS] + [r["cluster"], r["best_alt"] == "<del>",
                                                   r["best_alt"] in VOWELS]
        v += [r["free_label"] == "substitution", r["free_label"] == "deletion",
              float(r["free_conf"]) if r["free_conf"] is not None else 0.0]
        X.append(v)
    return np.asarray(X, dtype=np.float64)


def truth(rows):
    return np.array([r["label"] != "correct" for r in rows])


def predicted_heard(r):
    return None if r["best_alt"] == "<del>" else r["best_alt"]


def binary_metrics(y, score, threshold):
    from sklearn.metrics import roc_auc_score, average_precision_score
    pred = score >= threshold
    tp = int((pred & y).sum()); fp = int((pred & ~y).sum()); fn = int((~pred & y).sum())
    p = tp / (tp + fp) if tp + fp else float("nan")
    r = tp / (tp + fn) if tp + fn else float("nan")
    return {"auc": round(float(roc_auc_score(y, score)), 4) if 0 < y.sum() < len(y) else None,
            "ap": round(float(average_precision_score(y, score)), 4) if y.sum() else None,
            "precision": round(p, 4), "recall": round(r, 4),
            "f1": round(2 * p * r / (p + r), 4) if tp else 0.0, "flagged": int(pred.sum()),
            "errors": int(y.sum()), "targets": int(len(y))}


def threshold_for_precision(y, score, target):
    """Lowest threshold whose precision (on these rows) is >= target with >= 10 flags."""
    order = np.argsort(-score)
    ys = y[order]
    tp = np.cumsum(ys)
    k = np.arange(1, len(ys) + 1)
    prec = tp / k
    ok = np.where((prec >= target) & (k >= 10))[0]
    if not len(ok):
        return None
    return float(score[order][ok.max()])


def threshold_for_npv(y, score, target):
    """Highest threshold t such that rows with score < t are correct with rate >= target."""
    order = np.argsort(score)
    ys = y[order]
    ok_rate = np.cumsum(~ys) / np.arange(1, len(ys) + 1)
    good = np.where(ok_rate >= target)[0]
    if not len(good):
        return None
    return float(score[order][good.max()]) + 1e-12


def three_way(y, score, lo, hi, rows=None):
    err = score >= hi
    ok = score < lo
    unsure = ~err & ~ok
    out = {"coverage": round(float((~unsure).mean()), 4), "unsure": int(unsure.sum()),
           "error_verdicts": int(err.sum()), "correct_verdicts": int(ok.sum()),
           "error_precision": round(float(y[err].mean()), 4) if err.any() else None,
           "error_recall": round(float((err & y).sum() / max(y.sum(), 1)), 4),
           "correct_verdict_accuracy": round(float((~y[ok]).mean()), 4) if ok.any() else None,
           "decided_accuracy": round(float(((err & y) | (ok & ~y)).sum() / max((~unsure).sum(), 1)), 4)}
    if rows is not None:
        subs = [r for r, e, yy in zip(rows, err, y) if e and yy and r["label"] == "substitution"]
        dels = [r for r, e, yy in zip(rows, err, y) if e and yy and r["label"] == "deletion"]
        out["substitute_accuracy"] = round(np.mean([predicted_heard(r) is not None and
                                                    same_phone(r["heard"], predicted_heard(r))
                                                    for r in subs]), 4) if subs else None
        out["omission_accuracy"] = round(np.mean([r["best_alt"] == "<del>" for r in dels]), 4) if dels else None
        out["n_true_subs_flagged"] = len(subs)
        out["n_true_dels_flagged"] = len(dels)
    return out


def group_oof(model_fn, X, y, groups, folds=4, seed=0, weights=None):
    from sklearn.model_selection import GroupKFold
    oof = np.zeros(len(y))
    for train, test in GroupKFold(n_splits=folds).split(X, y, groups):
        m = model_fn()
        if weights is not None:
            m.fit(X[train], y[train], **{fit_weight_key(m): weights[train]})
        else:
            m.fit(X[train], y[train])
        oof[test] = m.predict_proba(X[test])[:, 1]
    return oof


def fit_weight_key(m):
    return "logisticregression__sample_weight" if hasattr(m, "steps") else "sample_weight"


def models():
    from sklearn.ensemble import HistGradientBoostingClassifier
    from sklearn.linear_model import LogisticRegression
    from sklearn.pipeline import make_pipeline
    from sklearn.preprocessing import StandardScaler
    return {
        "logreg": lambda: make_pipeline(StandardScaler(), LogisticRegression(C=0.3, max_iter=3000)),
        "gbdt": lambda: HistGradientBoostingClassifier(max_iter=200, learning_rate=0.05, max_leaf_nodes=15,
                                                       min_samples_leaf=20, l2_regularization=1.0),
    }


LADDER = (0.9, 0.8, 0.7, 0.6, 0.5)


def ssd_metrics(rows, scores, thresholds):
    from sklearn.metrics import roc_auc_score
    out = {}
    for name, phones in (("velar_KG", ("K", "G")), ("rhotic_R", ("R",))):
        idx = [i for i, r in enumerate(rows) if r["phone"] in phones and r["label_ssd"] != "ambiguous"]
        if not idx:
            continue
        y = np.array([rows[i]["label_ssd"] == "error" for i in idx])
        sc = np.asarray(scores)[idx]
        res = {"n": len(idx), "errors": int(y.sum()),
               "auc": round(float(roc_auc_score(y, sc)), 4) if 0 < y.sum() < len(y) else None}
        for key, t in thresholds.items():
            if t is None:
                continue
            pred = sc >= t
            tp = int((pred & y).sum())
            res[key] = {"flagged": int(pred.sum()), "precision": round(tp / pred.sum(), 4) if pred.sum() else None,
                        "recall": round(tp / y.sum(), 4) if y.sum() else None}
        out[name] = res
    return out


GROUPS = {"R": ("R",), "L": ("L",), "S/Z": ("S", "Z"), "SH/CH/JH": ("SH", "CH", "JH", "ZH"),
          "TH/DH": ("TH", "DH"), "K/G": ("K", "G"), "T/D": ("T", "D"), "F/V": ("F", "V"),
          "nasals": ("M", "N", "NG"), "other": ("P", "B", "W", "Y", "HH")}


def breakdown(rows, y, score):
    from sklearn.metrics import roc_auc_score
    out = {}
    for name, phones in GROUPS.items():
        idx = [i for i, r in enumerate(rows) if r["phone"] in phones]
        yy = y[idx]
        out[name] = {"n": len(idx), "errors": int(yy.sum()),
                     "auc": round(float(roc_auc_score(yy, score[idx])), 3) if 0 < yy.sum() < len(idx) else None}
    for task in sorted({r["task"] for r in rows}):
        idx = [i for i, r in enumerate(rows) if r["task"] == task]
        yy = y[idx]
        out[f"task:{task}"] = {"n": len(idx), "errors": int(yy.sum()),
                               "auc": round(float(roc_auc_score(yy, score[idx])), 3) if 0 < yy.sum() < len(idx) else None}
    return out


def ladder(y_in, s_in, y_dev, s_dev):
    out = {}
    for target in LADDER:
        t = threshold_for_precision(y_in, s_in, target)
        out[str(target)] = None if t is None else {"threshold": t, "dev": binary_metrics(y_dev, s_dev, t)}
    return out


def evaluate(inner_path, dev_path, out_dir, precision_target=0.9, npv_target=0.98, extra_eval=None,
             ssd_path=None):
    ssd = [json.loads(l) for l in Path(ssd_path).read_text().splitlines()] if ssd_path else None
    inner_all = [json.loads(l) for l in Path(inner_path).read_text().splitlines()]
    dev_all = [json.loads(l) for l in Path(dev_path).read_text().splitlines()]
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    report = {"precision_target": precision_target, "npv_target": npv_target}
    inner_real = [r for r in inner_all if not r["simulated"]]
    subsets = {"content": lambda r: not r["function_word"], "all": lambda r: True}
    for name, keep in subsets.items():
        inn = [r for r in inner_real if keep(r)]
        dev = [r for r in dev_all if keep(r) and not r["simulated"]]
        y_in, y_dev = truth(inn), truth(dev)
        sec = {"inner_targets": len(inn), "inner_errors": int(y_in.sum()),
               "dev_targets": len(dev), "dev_errors": int(y_dev.sum())}
        # (i) free decoding
        def free_score(rows):
            return np.array([(r["free_conf"] if r["free_conf"] is not None else 0.9)
                             if r["free_label"] != "correct" else 1 - r["free_conf"] for r in rows])
        sec["free_decode"] = {"dev_at_decode": binary_metrics(y_dev, free_score(dev), 0.5),
                              "dev_free_substitute_accuracy": substitute_acc_free(dev)}
        # (ii) raw GOP posterior
        gop_in = 1 - np.exp([r["log_post_correct"] for r in inn])
        gop_dev = 1 - np.exp([r["log_post_correct"] for r in dev])
        sec["gop"] = operating(y_in, gop_in, y_dev, gop_dev, dev, precision_target, npv_target)
        sec["gop"]["ladder"] = ladder(y_in, gop_in, y_dev, gop_dev)
        sec["gop"]["dev_breakdown"] = breakdown(dev, y_dev, gop_dev)
        if ssd is not None and name == "content":
            sec["gop"]["ssd"] = ssd_metrics(ssd, 1 - np.exp([r["log_post_correct"] for r in ssd]),
                                            {**sec["gop"]["thresholds"],
                                             **{f"p{k}": (v or {}).get("threshold") for k, v in sec["gop"]["ladder"].items()}})
        # (iii) classifiers fit on inner (child-grouped OOF for thresholds), w/ and w/o simulation
        for sim in (False, True):
            fit_rows = inn + ([r for r in inner_all if r["simulated"]] if sim else [])
            Xf, yf = matrix(fit_rows), truth(fit_rows)
            groups = np.array([r["speaker"] for r in fit_rows])
            weights = np.array([0.5 if r["simulated"] else 1.0 for r in fit_rows])
            real_mask = np.array([not r["simulated"] for r in fit_rows])
            for mname, fn in models().items():
                oof = group_oof(fn, Xf, yf, groups, weights=weights)
                m = fn()
                m.fit(Xf, yf, **{fit_weight_key(m): weights})
                p_dev = m.predict_proba(matrix(dev))[:, 1]
                key = f"{mname}{'+sim' if sim else ''}"
                sec[key] = operating(yf[real_mask], oof[real_mask], y_dev, p_dev, dev,
                                     precision_target, npv_target)
                sec[key]["ladder"] = ladder(yf[real_mask], oof[real_mask], y_dev, p_dev)
                sec[key]["dev_breakdown"] = breakdown(dev, y_dev, p_dev)
                if ssd is not None and name == "content":
                    p_ssd = m.predict_proba(matrix(ssd))[:, 1]
                    sec[key]["ssd"] = ssd_metrics(ssd, p_ssd, {
                        **sec[key]["thresholds"],
                        **{f"p{k}": (v or {}).get("threshold") for k, v in sec[key]["ladder"].items()}})
                if name == "content":
                    np.save(out_dir / f"dev-scores-{key}.npy", p_dev)
                    if extra_eval is not None:
                        sec[key]["extra"] = extra_eval(m, sec[key]["thresholds"])
        report[name] = sec
    (out_dir / "mdd.json").write_text(json.dumps(report, indent=2) + "\n")
    return report


def substitute_acc_free(rows):
    subs = [r for r in rows if r["label"] == "substitution" and r["free_label"] == "substitution"]
    return round(np.mean([same_phone(r["heard"], r["free_heard"]) for r in subs]), 4) if subs else None


def operating(y_in, s_in, y_dev, s_dev, dev_rows, precision_target, npv_target):
    from sklearn.metrics import roc_auc_score
    hi = threshold_for_precision(y_in, s_in, precision_target)
    hi80 = threshold_for_precision(y_in, s_in, 0.8)
    lo = threshold_for_npv(y_in, s_in, npv_target)
    # max-F1 threshold on inner
    best_t, best_f = 0.5, -1
    for t in np.unique(np.round(s_in, 4)):
        pred = s_in >= t
        tp = (pred & y_in).sum()
        if tp == 0:
            continue
        p, r = tp / pred.sum(), tp / y_in.sum()
        f = 2 * p * r / (p + r)
        if f > best_f:
            best_f, best_t = f, float(t)
    res = {"inner_auc": round(float(roc_auc_score(y_in, s_in)), 4),
           "thresholds": {"max_f1": best_t, "precision_hi": hi, "precision_80": hi80, "npv_lo": lo},
           "dev_max_f1_threshold": binary_metrics(y_dev, s_dev, best_t)}
    if hi is not None:
        res["dev_at_precision_threshold"] = binary_metrics(y_dev, s_dev, hi)
    if hi80 is not None:
        res["dev_at_precision80_threshold"] = binary_metrics(y_dev, s_dev, hi80)
    lo_eff = lo if lo is not None else 0.0
    hi_eff = hi if hi is not None else (hi80 if hi80 is not None else best_t)
    if lo_eff > hi_eff:
        lo_eff = hi_eff
    res["three_way_inner"] = three_way(y_in, s_in, lo_eff, hi_eff)
    res["three_way_dev"] = three_way(y_dev, s_dev, lo_eff, hi_eff, dev_rows)
    res["three_way_thresholds"] = {"lo": lo_eff, "hi": hi_eff}
    return res


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    f = sub.add_parser("features")
    f.add_argument("lp", type=Path); f.add_argument("split"); f.add_argument("out", type=Path)
    f.add_argument("--simulate", action="store_true")
    e = sub.add_parser("evaluate")
    e.add_argument("inner", type=Path); e.add_argument("dev", type=Path); e.add_argument("out", type=Path)
    e.add_argument("--ssd", type=Path)
    args = ap.parse_args()
    if args.cmd == "features":
        rows = build_features(args.lp, args.split, args.simulate)
        with args.out.open("w") as s:
            for r in rows:
                s.write(json.dumps(r, default=float) + "\n")
        c = Counter((r["simulated"], r["label"]) for r in rows)
        print(args.out, dict(c))
    else:
        rep = evaluate(args.inner, args.dev, args.out, ssd_path=args.ssd)
        print(json.dumps({k: {m: v.get("three_way_dev", v) if isinstance(v, dict) else v
                              for m, v in rep[k].items()} for k in ("content",)}, indent=1)[:4000])


if __name__ == "__main__":
    main()


def baseline_free(hyps, rows, keep=lambda t: not t["function_word"]):
    """Released-Pasketti free decoding: canonical vs decoded alignment, no confidence."""
    from .lexicon import target_labels
    y, pred, subs_ok, subs_n = [], [], 0, 0
    for row in rows:
        if not eligible(row):
            continue
        labels = target_labels(row["canonical"], hyps[row["id"]]["phones"])
        for t in row["targets"]:
            if not keep(t):
                continue
            lab, heard = labels[t["index"]]
            y.append(t["label"] != "correct")
            pred.append(lab != "correct")
            if t["label"] == "substitution" and lab == "substitution":
                subs_n += 1
                subs_ok += same_phone(t["heard"], heard)
    y, pred = np.array(y), np.array(pred)
    tp = int((y & pred).sum())
    p = tp / pred.sum() if pred.sum() else float("nan")
    r = tp / y.sum()
    return {"targets": int(len(y)), "errors": int(y.sum()), "flagged": int(pred.sum()),
            "precision": round(float(p), 4), "recall": round(float(r), 4),
            "f1": round(float(2 * p * r / (p + r)), 4) if tp else 0.0,
            "substitute_accuracy": round(subs_ok / subs_n, 4) if subs_n else None}


def baseline_ssd_pasketti(out):
    from .infer import pasketti_greedy
    from .phones import ipa_to_phones
    from .ultrasuite import read_segment, ssd_rows
    from .lexicon import target_labels
    rows = ssd_rows()
    texts, _ = pasketti_greedy([read_segment(r["audio"], r["start"], r["end"]) for r in rows])
    res = {}
    for name, phones in (("velar_KG", ("K", "G")), ("rhotic_R", ("R",))):
        y, pred = [], []
        for r, t in zip(rows, texts):
            if r["target_phone"] not in phones or r["label"] == "ambiguous":
                continue
            lab = target_labels(r["pron"], ipa_to_phones(t)[0])[r["target_index"]][0]
            y.append(r["label"] == "error"); pred.append(lab != "correct")
        y, pred = np.array(y), np.array(pred)
        tp = int((y & pred).sum())
        res[name] = {"n": int(len(y)), "errors": int(y.sum()), "flagged": int(pred.sum()),
                     "precision": round(tp / pred.sum(), 4) if pred.sum() else None,
                     "recall": round(tp / y.sum(), 4)}
    Path(out).write_text(json.dumps(res, indent=2) + "\n")
    return res


def evaluate_outer_fit(outer_path, inner_path, dev_path, ssd_path, out_path):
    """Fit scorers on TRAIN-outer features (recognizer's own training clips), pick thresholds on
    the held-out inner children, report on DEV and SSD. Compares against inner-only fitting."""
    read = lambda p: [json.loads(l) for l in Path(p).read_text().splitlines()]
    outer = [r for r in read(outer_path) if not r["function_word"]]
    inner = [r for r in read(inner_path) if not r["function_word"] and not r["simulated"]]
    dev = [r for r in read(dev_path) if not r["function_word"] and not r["simulated"]]
    ssd = read(ssd_path)
    y_in, y_dev = truth(inner), truth(dev)
    report = {}
    for sim in (False, True):
        rows = [r for r in outer if sim or not r["simulated"]]
        X, y = matrix(rows), truth(rows)
        w = np.array([0.5 if r["simulated"] else 1.0 for r in rows])
        for name, fn in models().items():
            m = fn()
            m.fit(X, y, **{fit_weight_key(m): w})
            s_in = m.predict_proba(matrix(inner))[:, 1]
            s_dev = m.predict_proba(matrix(dev))[:, 1]
            key = f"outer-{name}{'+sim' if sim else ''}"
            res = operating(y_in, s_in, y_dev, s_dev, dev, 0.9, 0.98)
            res["ladder"] = ladder(y_in, s_in, y_dev, s_dev)
            res["dev_breakdown"] = breakdown(dev, y_dev, s_dev)
            res["ssd"] = ssd_metrics(ssd, m.predict_proba(matrix(ssd))[:, 1], {
                **res["thresholds"], **{f"p{k}": (v or {}).get("threshold") for k, v in res["ladder"].items()}})
            report[key] = res
            print(key, res["inner_auc"], res["dev_max_f1_threshold"], res["ssd"]["velar_KG"]["auc"],
                  res["ssd"]["rhotic_R"]["auc"], flush=True)
    Path(out_path).write_text(json.dumps(report, indent=2) + "\n")
    return report


def evaluate_with_synth(outer_path, inner_path, dev_path, ssd_path, synth_path, out_path, weight=0.5):
    """Real-only vs real+synthetic scorer training. Synthetic voices are split 80/20; the 20%
    held-out voices give a secondary per-target diagnostic only. Selection uses inner (real)."""
    from sklearn.metrics import average_precision_score, roc_auc_score
    read = lambda p: [json.loads(l) for l in Path(p).read_text().splitlines()]
    outer = [r for r in read(outer_path) if not r["function_word"] and not r["simulated"]]
    inner = [r for r in read(inner_path) if not r["function_word"] and not r["simulated"]]
    dev = [r for r in read(dev_path) if not r["function_word"] and not r["simulated"]]
    ssd, synth = read(ssd_path), read(synth_path)
    voices = sorted({r["speaker"] for r in synth})
    held = set(random.Random(3).sample(voices, max(1, len(voices) // 5)))
    s_train = [r for r in synth if r["speaker"] not in held]
    s_test = [r for r in synth if r["speaker"] in held]
    y_in, y_dev, y_st = truth(inner), truth(dev), truth(s_test)
    report = {"synth_rows": len(synth), "synth_heldout_voices": sorted(held), "weight": weight}
    for name, rows in (("real", outer), ("real+synth", outer + s_train)):
        X, y = matrix(rows), truth(rows)
        w = np.array([weight if r.get("synthetic") else 1.0 for r in rows])
        m = models()["logreg"]()
        m.fit(X, y, logisticregression__sample_weight=w)
        s_in, s_dev, s_s = (m.predict_proba(matrix(r))[:, 1] for r in (inner, dev, s_test))
        res = operating(y_in, s_in, y_dev, s_dev, dev, 0.9, 0.98)
        res["inner_ap"] = round(float(average_precision_score(y_in, s_in)), 4)
        res["ladder"] = ladder(y_in, s_in, y_dev, s_dev)
        res["dev_breakdown"] = breakdown(dev, y_dev, s_dev)
        res["ssd"] = ssd_metrics(ssd, m.predict_proba(matrix(ssd))[:, 1], {
            **res["thresholds"], **{f"p{k}": (v or {}).get("threshold") for k, v in res["ladder"].items()}})
        t = res["thresholds"]["max_f1"]
        per_target = {}
        for ph in sorted({r["phone"] for r in s_test}):
            idx = [i for i, r in enumerate(s_test) if r["phone"] == ph]
            yy = y_st[idx]
            if 0 < yy.sum() < len(idx):
                pred = s_s[idx] >= t
                per_target[ph] = {"n": len(idx), "errors": int(yy.sum()),
                                  "auc": round(float(roc_auc_score(yy, s_s[idx])), 3),
                                  "recall_at_thr": round(float((pred & yy).sum() / yy.sum()), 3),
                                  "precision_at_thr": round(float((pred & yy).sum() / max(pred.sum(), 1)), 3)}
        res["synth_heldout"] = {"auc": round(float(roc_auc_score(y_st, s_s)), 4), "per_target": per_target}
        report[name] = res
        print(name, "inner auc/ap", res["inner_auc"], res["inner_ap"], "dev", res["dev_max_f1_threshold"],
              "ssd", res["ssd"]["velar_KG"]["auc"], res["ssd"]["rhotic_R"]["auc"], "synth", res["synth_heldout"]["auc"],
              flush=True)
    Path(out_path).write_text(json.dumps(report, indent=2) + "\n")
    return report
