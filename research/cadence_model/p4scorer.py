"""Phase-4 scorer fit and per-phone "clear" thresholds (positive-only).

    python -m cadence_model.p4scorer FEATS_DIR OUT_DIR [--extra TRACE.jsonl ...] [--budget BUDGET.json]
                                     [--write-budget] [--version V]

FEATS_DIR holds ``gfta-feats.jsonl``, ``inner-feats.jsonl`` and ``cal-feats.jsonl`` (phase-2 format)
from ONE recognizer. ``--extra`` adds phase-4 traces (rows with ``feats`` and ``truth``; ambiguous
targets dropped) as fit data, each source with its own speaker folds.

Scorer: the phase-2 v3 recipe exactly (``operating_v3``: GBDT, 5-fold GroupKFold by speaker with
``fold_ids``), so with no extras it reproduces v3's out-of-fold CAL scores.

Thresholds (pre-declared in phase4/STATUS.md, Fix 1): per phone (pooled over the phone's v3 class
if the phone has < 30 threshold-fit errors), ``threshold_correct`` = the largest t <= 0.5 whose
out-of-fold false-clear rate P(p < t | error) on CAL + JIBO-inner errors is <= B_phone, where
B_phone = max(v3-positive's own OOF false-clear for that phone, 1%) (``--budget``; written from the
v3 reproduction with ``--write-budget``). Every class gets ``threshold_error: null``.
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path

import numpy as np

from .mdd import matrix
from .operating_v3 import fit_model, fold_ids, predict, read
from .p2eval import GROUPS, group_of
from .phones import CONSONANTS

MIN_ERRORS = 30
FLOOR = 0.01
CAP = 0.5


def load_fit(feats_dir, extras, no_gfta=False):
    gfta = [] if no_gfta else read(feats_dir / "gfta-feats.jsonl")
    inner = [r for r in read(feats_dir / "inner-feats.jsonl") if not r["function_word"] and not r["simulated"]]
    cal = read(feats_dir / "cal-feats.jsonl")
    for src, rows in (("gfta", gfta), ("inner", inner), ("cal", cal)):
        for r in rows:
            r["_src"] = src
    extra_rows = []
    for path in extras:
        for t in read(path):
            if t["feats"] is None or t["truth"] == "ambiguous":
                continue
            f = dict(t["feats"])
            f.update(_src=f"x:{Path(path).stem}", speaker=t["speaker"], id=t["id"],
                     label="correct" if t["truth"] == "correct" else "substitution")
            extra_rows.append(f)
    return gfta + inner + cal + extra_rows


WEAK = ("L", "TH", "DH", "CH", "SH", "ZH", "JH", "T")
N_NUMERIC = 13  # mdd.NUMERIC; the next len(CONSONANTS) columns are the phone one-hot


def fit_weighted(X, y, w):
    from sklearn.ensemble import HistGradientBoostingClassifier
    from .operating_v3 import GBDT
    return HistGradientBoostingClassifier(random_state=0, **GBDT).fit(X, y, sample_weight=w)


def oof_fit(rows, kind="gbdt", no_phone=False, weak_weight=1.0):
    X = matrix(rows)
    if no_phone:  # constant columns: trees never split on phone identity, column layout unchanged
        X[:, N_NUMERIC:N_NUMERIC + len(CONSONANTS)] = 0.0
    y = np.array([r["label"] != "correct" for r in rows])
    w = np.array([weak_weight if r["phone"] in WEAK else 1.0 for r in rows])
    fit = (lambda X_, y_, w_: fit_model(kind, X_, y_)) if weak_weight == 1.0 else fit_weighted
    folds = fold_ids([r["speaker"] for r in rows])
    oof = np.zeros(len(y))
    for k in range(5):
        tr = folds != k
        oof[~tr] = predict(fit(X[tr], y[tr], w[tr]), X[~tr])
    return y, oof, fit(X, y, w)


def false_clear(y, s, t):
    e = y
    return float((s[e] < t).mean()) if e.any() else None


def threshold_for(s_err, budget):
    """Largest t <= CAP with mean(s_err < t) <= budget."""
    se = np.sort(s_err)
    k = int(np.floor(budget * len(se)))  # at most k errors may fall below t
    t = se[k] if k < len(se) else CAP
    return float(min(t, CAP))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("feats", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("--extra", action="append", default=[])
    ap.add_argument("--budget", type=Path)
    ap.add_argument("--write-budget", action="store_true",
                    help="compute B_phone from THIS fit under the v3-positive thresholds (v3 reproduction only)")
    ap.add_argument("--v3-scorer", type=Path,
                    default=Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model/bundle-v3-positive/scorer.json")
    ap.add_argument("--version", default="cadence-phone-v4-positive")
    ap.add_argument("--no-gfta", action="store_true")
    ap.add_argument("--no-phone", action="store_true", help="ablation: no phone-identity features")
    ap.add_argument("--weak-weight", type=float, default=1.0, help="sample weight of weak-phone targets")
    ap.add_argument("--voicing", action="store_true", help="features built with TH/DH voicing tolerance")
    ap.add_argument("--flap", action="store_true", help="features were built with flap equivalence; mark the scorer")
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    rows = load_fit(a.feats, a.extra, a.no_gfta)
    y, oof, final = oof_fit(rows, no_phone=a.no_phone, weak_weight=a.weak_weight)
    src = np.array([r["_src"] for r in rows])
    phone = np.array([r["phone"] for r in rows])
    thr_mask = (src == "cal") | ((src == "inner") & y)  # threshold-fit data: CAL + JIBO-inner errors
    with (a.out / "oof.jsonl").open("w") as f:
        for r, yy, s in zip(rows, y, oof):
            f.write(json.dumps({"id": r.get("id"), "index": r["index"], "phone": r["phone"], "src": r["_src"],
                                "speaker": r["speaker"], "error": bool(yy), "p": float(s)}) + "\n")
    v3 = json.loads(a.v3_scorer.read_text())
    v3_t = {p: c["threshold_correct"] for c in v3["classes"].values() for p in c["phones"]}
    report = {"fit_rows": len(rows), "sources": {s: int((src == s).sum()) for s in sorted(set(src))}, "phones": {}}
    if a.write_budget:
        budget = {}
        for p in CONSONANTS:
            m = thr_mask & (phone == p) & y
            budget[p] = {"v3_false_clear": false_clear(y[m], oof[m], v3_t[p]) if m.any() else None,
                         "errors": int(m.sum())}
            budget[p]["budget"] = max(budget[p]["v3_false_clear"] or 0.0, FLOOR)
        (a.out / "budget.json").write_text(json.dumps(budget, indent=1) + "\n")
    else:
        budget = json.loads(a.budget.read_text())
    classes = {}
    for p in CONSONANTS:
        g = group_of(p)
        m_err = thr_mask & y & (phone == p)
        pooled = m_err.sum() < MIN_ERRORS
        if pooled:
            m_err = thr_mask & y & np.isin(phone, GROUPS[g])
        t = threshold_for(oof[m_err], budget[p]["budget"])
        m_ok = thr_mask & ~y & (phone == p)
        classes[p] = {"phones": [p], "threshold_error": None, "threshold_correct": t}
        report["phones"][p] = {"threshold_correct": round(t, 4), "pooled_over_class": bool(pooled),
                               "budget": budget[p]["budget"], "fit_errors": int(m_err.sum()),
                               "oof_false_clear": round(false_clear(y[m_err], oof[m_err], t), 4),
                               "oof_accept_cal_correct": round(float((oof[m_ok] < t).mean()), 4) if m_ok.any() else None,
                               "v3_threshold": v3_t[p],
                               "v3_accept_cal_correct": round(float((oof[m_ok] < v3_t[p]).mean()), 4) if m_ok.any() else None}
    from .gbdt_json import export
    from .operating_v3 import GBDT
    scorer = {"kind": "gbdt", "gbdt": export(final), "params": GBDT, "classes": classes,
              "threshold_correct": min(c["threshold_correct"] for c in classes.values()),
              "named_patterns": {}, "omission_phones": [], "identity_requires_free_agreement": False,
              "fit": "+".join(sorted(set(src))), "version": a.version,
              "flap_t_equiv": bool(a.flap), "dental_voicing_equiv": bool(a.voicing), "no_phone_features": bool(a.no_phone), "weak_weight": a.weak_weight,
              "threshold_rule": "phase4 Fix 1: per-phone OOF false-clear <= max(v3, 1%) on CAL + JIBO-inner errors"}
    (a.out / "scorer.json").write_text(json.dumps(scorer) + "\n")
    (a.out / "thresholds.json").write_text(json.dumps(report, indent=1) + "\n")
    for p, r in report["phones"].items():
        print(f"{p:3} t={r['threshold_correct']:.3f} (v3 {r['v3_threshold']:.3f}) budget={r['budget']:.3f} "
              f"fc={r['oof_false_clear']:.3f} acceptCAL {r['v3_accept_cal_correct']} -> {r['oof_accept_cal_correct']}"
              f"{' pooled' if r['pooled_over_class'] else ''}")


if __name__ == "__main__":
    main()
