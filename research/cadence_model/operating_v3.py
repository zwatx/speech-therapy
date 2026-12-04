"""Phase-2 (v3) scorer and per-class operating points.

    python -m cadence_model.operating_v3 FEATS_DIR OUT_DIR [--with-cal] [--per-group]

FEATS_DIR (all from ONE recognizer): ``gfta-feats.jsonl`` and ``cal-feats.jsonl`` (p2eval feats),
``inner-feats.jsonl`` (mdd features on JIBO TRAIN-inner).

* Scorer: logistic regression on GFTA targets + JIBO inner content-word consonants. Out-of-fold
  predictions come from 5-fold GroupKFold by child. With ``--with-cal`` the CAL children are
  added as extra fit data with their own child folds, so every CAL prediction used for
  thresholds is out-of-fold; without it CAL is fully held out from fitting.
  GFTA was in Pasketti's training (and in the v3 recognizer's), so GFTA-derived numbers are
  optimistic and are never used for thresholds.
* Per class (``p2eval.GROUPS``): ``threshold_error`` = lowest threshold whose flagged CAL set has
  precision >= 0.85 with >= 20 flags, raised if needed so that <= 3% of correctly produced JIBO
  inner targets of that class (grouped OOF) are flagged. No admissible threshold -> no error
  verdicts for that class. ``threshold_correct`` = highest threshold below which CAL targets of the
  class are truly correct at >= NPV_CAL and inner OOF at >= NPV_INNER (pooled fallback for thin
  classes).
* Named substitutes: (expected -> heard) pairs with identity precision >= 0.85 and n >= 15 among
  CAL flagged items; omission likewise per expected phone.
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path

import numpy as np

from .mdd import matrix, truth
from .p2eval import GROUPS, group_of, wilson
from .phones import pattern as name_pattern

PRECISION = 0.85
MIN_FLAGS = 20
MAX_FA_INNER = 0.03
NPV_INNER = 0.98
NPV_CAL = 0.90
ID_PRECISION = 0.85
ID_MIN = 15
C = 0.3


def read(p):
    return [json.loads(l) for l in Path(p).read_text().splitlines() if l]


def fit_logreg(X, y, w=None):
    from sklearn.linear_model import LogisticRegression
    mean, scale = X.mean(0), X.std(0) + 1e-9
    m = LogisticRegression(C=C, max_iter=5000).fit((X - mean) / scale, y, sample_weight=w)
    return {"coef": m.coef_[0].tolist(), "bias": float(m.intercept_[0]), "mean": mean.tolist(),
            "scale": scale.tolist()}


GBDT = dict(max_iter=300, learning_rate=0.05, max_leaf_nodes=31, min_samples_leaf=40, l2_regularization=1.0)


def fit_model(kind, X, y):
    if kind == "gbdt":
        from sklearn.ensemble import HistGradientBoostingClassifier
        return HistGradientBoostingClassifier(random_state=0, **GBDT).fit(X, y)
    return fit_logreg(X, y)


def predict(model, X):
    if not isinstance(model, dict):
        return model.predict_proba(X)[:, 1]
    z = model["bias"] + ((X - np.asarray(model["mean"])) / np.asarray(model["scale"])) @ np.asarray(model["coef"])
    return 1 / (1 + np.exp(-z))


def fold_ids(groups, k=5, salt=0):
    """Deterministic child -> fold assignment (sorted children, round robin)."""
    uniq = sorted(set(groups))
    rng = np.random.default_rng(salt)
    order = rng.permutation(len(uniq))
    fold = {uniq[i]: int(r % k) for r, i in enumerate(order)}
    return np.array([fold[g] for g in groups])


def precision_threshold(y, s, target=PRECISION, min_flags=MIN_FLAGS):
    order = np.argsort(-s)
    ys, ss = y[order], s[order]
    k = np.arange(1, len(ys) + 1)
    prec = np.cumsum(ys) / k
    idx = np.where((prec >= target) & (k >= min_flags))[0]
    return None if not len(idx) else float(ss[idx.max()])


def fa_threshold(y, s, max_rate=MAX_FA_INNER):
    neg = np.sort(s[~y])[::-1]
    if not len(neg):
        return 0.0
    k = int(np.floor(max_rate * len(neg)))
    return float(neg[k]) + 1e-9 if k < len(neg) else 0.0


def npv_threshold(y, s, target):
    order = np.argsort(s)
    ys = y[order]
    ok = np.cumsum(~ys) / np.arange(1, len(ys) + 1)
    good = np.where(ok >= target)[0]
    return None if not len(good) else float(s[order][good.max()]) + 1e-12


def stats(y, s, t_err, t_ok):
    flag = s >= t_err if t_err is not None else np.zeros(len(s), bool)
    ok = (s < t_ok) & ~flag if t_ok is not None else np.zeros(len(s), bool)
    tp = int((flag & y).sum())
    return {"n": int(len(y)), "errors": int(y.sum()), "flagged": int(flag.sum()),
            "precision": round(tp / flag.sum(), 4) if flag.any() else None,
            "precision_ci95": wilson(tp, int(flag.sum())),
            "recall": round(tp / y.sum(), 4) if y.sum() else None,
            "false_error_rate": round(float((flag & ~y).sum() / max((~y).sum(), 1)), 4),
            "correct_verdicts": int(ok.sum()),
            "correct_verdict_accuracy": round(float((~y[ok]).mean()), 4) if ok.any() else None,
            "coverage": round(float((flag | ok).mean()), 4) if len(y) else None}


def auc(y, s):
    from sklearn.metrics import roc_auc_score
    return round(float(roc_auc_score(y, s)), 4) if 0 < y.sum() < len(y) else None


def agrees(r):
    """Free (greedy) decoding hears the same competitor the GOP scorer ranked first."""
    alt = r["best_alt"]
    if alt == "<del>":
        return r.get("free_label") == "deletion"
    heard = r.get("free_heard")
    return heard == alt or (alt in ("T", "DX") and heard in ("T", "DX"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("feats", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("--with-cal", action="store_true")
    ap.add_argument("--no-gfta", action="store_true", help="ablation: fit on JIBO inner (+CAL) only")
    ap.add_argument("--version", default="cadence-phone-v3")
    ap.add_argument("--model", choices=["logreg", "gbdt"], default="logreg")
    ap.add_argument("--select-target", type=float, default=PRECISION,
                    help="precision used to pick thresholds on CAL (>= 0.85; higher leaves a margin)")
    ap.add_argument("--identity-agree", action="store_true",
                    help="name a substitute/omission only when free decoding agrees with the best competitor")
    ap.add_argument("--min-cross", type=float, default=None,
                    help="enable a class only if the CAL child cross-half precision reaches this")
    a = ap.parse_args()
    sel = a.select_target
    a.out.mkdir(parents=True, exist_ok=True)
    gfta = [] if a.no_gfta else read(a.feats / "gfta-feats.jsonl")
    inner = [r for r in read(a.feats / "inner-feats.jsonl") if not r["function_word"] and not r["simulated"]]
    cal = read(a.feats / "cal-feats.jsonl")
    for r in gfta:
        r["_src"] = "gfta"
    for r in inner:
        r["_src"] = "inner"
    for r in cal:
        r["_src"] = "cal"
    fit_rows = gfta + inner + (cal if a.with_cal else [])
    X, y = matrix(fit_rows), truth(fit_rows)
    groups = [r["speaker"] for r in fit_rows]
    folds = fold_ids(groups)
    oof = np.zeros(len(y))
    for k in range(5):
        tr = folds != k
        m = fit_model(a.model, X[tr], y[tr])
        oof[~tr] = predict(m, X[~tr])
    final = fit_model(a.model, X, y)
    src = np.array([r["_src"] for r in fit_rows])
    s_in, y_in = oof[src == "inner"], y[src == "inner"]
    if a.with_cal:
        s_cal, y_cal = oof[src == "cal"], y[src == "cal"]
    else:
        s_cal, y_cal = predict(final, matrix(cal)), truth(cal)
    s_gf, y_gf = oof[src == "gfta"], y[src == "gfta"]
    g_in = np.array([group_of(r["phone"]) for r in inner])
    g_cal = np.array([group_of(r["phone"]) for r in cal])
    report = {"model": a.model, "fit": "GFTA + JIBO inner" + (" + CAL (OOF)" if a.with_cal else "") if not a.no_gfta else
              "JIBO inner" + (" + CAL (OOF)" if a.with_cal else ""),
              "fit_rows": len(fit_rows), "precision_target": PRECISION, "min_flags": MIN_FLAGS,
              "max_false_error_inner": MAX_FA_INNER, "npv_inner": NPV_INNER, "npv_cal": NPV_CAL,
              "auc": {"inner_oof": auc(y_in, s_in), "cal": auc(y_cal, s_cal),
                      "gfta_oof_optimistic": auc(y_gf, s_gf) if len(s_gf) else None},
              "classes": {}}
    pooled_ok_inner = npv_threshold(y_in, s_in, NPV_INNER) or 0.0
    pooled_ok = min(pooled_ok_inner, npv_threshold(y_cal, s_cal, NPV_CAL) or 0.0)
    report["pooled_threshold_correct"] = pooled_ok
    classes = {}
    for g, phones in GROUPS.items():
        mi, mc = g_in == g, g_cal == g
        t_prec = precision_threshold(y_cal[mc], s_cal[mc], sel) if mc.any() else None
        t_fa = fa_threshold(y_in[mi], s_in[mi]) if mi.sum() >= 30 else None
        if t_prec is None:
            t_err = None
        else:
            t_err = max(t_prec, t_fa if t_fa is not None else 1.0)
            # after raising, the flagged CAL set must still meet the precision target
            fl = s_cal[mc] >= t_err
            if fl.sum() < MIN_FLAGS or y_cal[mc][fl].mean() < sel:
                t_err = None
        ok_c = npv_threshold(y_cal[mc], s_cal[mc], NPV_CAL) if mc.sum() >= 50 else None
        # classes too thin in JIBO inner use the pooled inner threshold; never call a target correct
        # when P(error) >= 0.5
        ok_i = npv_threshold(y_in[mi], s_in[mi], NPV_INNER) if mi.sum() >= 50 else pooled_ok_inner
        cands = [t for t in (ok_c, ok_i, 0.5) if t is not None]
        t_ok = min(cands)
        if t_err is not None:
            t_ok = min(t_ok, t_err)
        classes[g] = {"phones": list(phones), "threshold_error": t_err, "threshold_correct": t_ok}
        report["classes"][g] = {"threshold_precision_cal": t_prec, "threshold_false_error_inner": t_fa,
                                "threshold_error": t_err, "threshold_correct": t_ok,
                                "cal": stats(y_cal[mc], s_cal[mc], t_err, t_ok),
                                "inner_oof": stats(y_in[mi], s_in[mi], t_err, t_ok),
                                "cal_auc": auc(y_cal[mc], s_cal[mc]), "inner_auc": auc(y_in[mi], s_in[mi])}
        for corpus in sorted({r["corpus"] for r in cal}):
            mcc = mc & np.array([r["corpus"] == corpus for r in cal])
            report["classes"][g][f"cal:{corpus}"] = stats(y_cal[mcc], s_cal[mcc], t_err, t_ok)
    # Honest estimate of threshold selection on CAL: choose on half the CAL children, apply to the
    # other half (both directions, 2 child splits), pooled. Deployment uses all CAL children.
    spk = np.array([r["speaker"] for r in cal])
    cross = {}
    for g in GROUPS:
        mc = g_in_cal = g_cal == g
        mi = g_in == g
        t_fa = fa_threshold(y_in[mi], s_in[mi]) if mi.sum() >= 30 else None
        tp = fl_n = err_n = 0
        for salt in (1, 2):
            half = fold_ids(list(spk), k=2, salt=salt) == 0
            for a_, b_ in ((half, ~half), (~half, half)):
                t = precision_threshold(y_cal[mc & a_], s_cal[mc & a_], sel)
                if t is not None:
                    t = max(t, t_fa if t_fa is not None else 1.0)
                    fa = s_cal[mc & a_] >= t
                    if fa.sum() < MIN_FLAGS or y_cal[mc & a_][fa].mean() < sel:
                        t = None
                fl = (s_cal >= t) & mc & b_ if t is not None else np.zeros(len(s_cal), bool)
                tp += int((fl & y_cal).sum()); fl_n += int(fl.sum()); err_n += int((y_cal & mc & b_).sum())
        cross[g] = {"flagged": fl_n, "precision": round(tp / fl_n, 4) if fl_n else None,
                    "ci95": wilson(tp, fl_n), "recall": round(tp / err_n, 4) if err_n else None}
    report["cal_cross_estimate"] = cross
    report["select_target"], report["min_cross"] = sel, a.min_cross
    if a.min_cross is not None:
        for g in GROUPS:
            c = cross[g]
            if classes[g]["threshold_error"] is not None and (c["precision"] is None or c["precision"] < a.min_cross):
                report["classes"][g]["disabled_by_cross_check"] = c
                classes[g]["threshold_error"] = None
                mc = g_cal == g
                mi = g_in == g
                report["classes"][g]["threshold_error"] = None
                report["classes"][g]["cal"] = stats(y_cal[mc], s_cal[mc], None, classes[g]["threshold_correct"])
                report["classes"][g]["inner_oof"] = stats(y_in[mi], s_in[mi], None, classes[g]["threshold_correct"])
    # named identity among CAL flagged items
    pairs = defaultdict(list)
    for r, s in zip(cal, s_cal):
        t = classes[group_of(r["phone"])]["threshold_error"]
        if t is None or s < t:
            continue
        alt = r["best_alt"]
        if a.identity_agree and not agrees(r):
            continue
        if alt == "<del>":
            pairs[(r["phone"], "<del>")].append(r["verdict"] == "omission")
        else:
            heard = r["heard"]
            pairs[(r["phone"], alt)].append(r["verdict"] == "substitution" and heard is not None and
                                            (heard == alt or (alt in ("T", "DX") and heard in ("T", "DX"))))
    named, omission, id_report = {}, [], {}
    for (e, h), oks in sorted(pairs.items(), key=lambda kv: -len(kv[1])):
        prec = float(np.mean(oks))
        allowed = len(oks) >= ID_MIN and prec >= ID_PRECISION
        id_report[f"{e}->{h}"] = {"n": len(oks), "identity_correct": int(sum(oks)), "precision": round(prec, 4),
                                  "ci95": wilson(int(sum(oks)), len(oks)), "allowed": allowed}
        if not allowed:
            continue
        if h == "<del>":
            omission.append(e)
        else:
            pat = name_pattern(e, h) or "substitution"
            named.setdefault(pat, {}).setdefault(e, []).append(h)
    report["identity"] = id_report
    if a.model == "gbdt":
        from .gbdt_json import export
        body = {"kind": "gbdt", "gbdt": export(final), "params": GBDT}
    else:
        body = {"kind": "logreg", **final}
    scorer = {**body, "classes": classes, "threshold_correct": pooled_ok,
              "named_patterns": named, "omission_phones": omission,
              "identity_requires_free_agreement": bool(a.identity_agree),
              "precision_target": PRECISION, "fit": report["fit"], "version": a.version}
    (a.out / "scorer.json").write_text(json.dumps(scorer, indent=2) + "\n")
    (a.out / "operating.json").write_text(json.dumps(report, indent=2) + "\n")
    np.save(a.out / "cal-scores.npy", s_cal)
    short = {g: {"t_err": c["threshold_error"], "t_ok": round(c["threshold_correct"], 4) if c["threshold_correct"] else None,
                 "cal": {k: report["classes"][g]["cal"][k] for k in ("n", "errors", "flagged", "precision", "recall",
                                                                      "correct_verdict_accuracy", "coverage")},
                 "inner_fa": report["classes"][g]["inner_oof"]["false_error_rate"], "cal_auc": report["classes"][g]["cal_auc"]}
             for g, c in classes.items()}
    print(json.dumps({"auc": report["auc"], "pooled_ok": pooled_ok, "classes": short,
                      "named": named, "omission": omission}, indent=1))


if __name__ == "__main__":
    main()
