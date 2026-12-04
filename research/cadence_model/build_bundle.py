"""(Superseded by operating.py for bundle v2.1.) Fit the scorer on TRAIN-inner features and write a service bundle.

    python -m cadence_model.build_bundle OUT_DIR --models ckpt[,ckpt] --inner-feats F.jsonl \
        --gates gates.json --version cadence-phone-v2-YYYYMMDD [--simulate] [--min-recall 0.1]

Thresholds come from child-grouped out-of-fold predictions on inner (never DEV):
``threshold_error`` = lowest score reaching the strictest precision in the ladder
(0.9, 0.8, ...) that still keeps >= min-recall; ``threshold_correct`` keeps >= 98% of
"correct" verdicts truly correct. Between the two the service answers ``unsure``.
"""
import argparse
import json
import os
from pathlib import Path

import numpy as np

from .mdd import LADDER, group_oof, matrix, models, threshold_for_npv, threshold_for_precision, truth


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out", type=Path)
    ap.add_argument("--models", required=True)
    ap.add_argument("--inner-feats", type=Path, required=True)
    ap.add_argument("--fit-feats", type=Path, help="fit on these rows (e.g. TRAIN-outer); thresholds then "
                                                  "come from direct predictions on --inner-feats")
    ap.add_argument("--gates", type=Path, required=True)
    ap.add_argument("--version", required=True)
    ap.add_argument("--simulate", action="store_true")
    ap.add_argument("--min-recall", type=float, default=0.1)
    ap.add_argument("--npv", type=float, default=0.98)
    ap.add_argument("--distortion-share", type=float, default=0.0)
    args = ap.parse_args()
    rows = [json.loads(l) for l in args.inner_feats.read_text().splitlines()]
    rows = [r for r in rows if not r["function_word"] and (args.simulate or not r["simulated"])]
    X, y = matrix(rows), truth(rows)
    groups = np.array([r["speaker"] for r in rows])
    weights = np.array([0.5 if r["simulated"] else 1.0 for r in rows])
    real = np.array([not r["simulated"] for r in rows])
    fn = models()["logreg"]
    if args.fit_feats:
        fit_rows = [json.loads(l) for l in args.fit_feats.read_text().splitlines()]
        fit_rows = [r for r in fit_rows if not r["function_word"] and (args.simulate or not r["simulated"])]
        Xf, yf = matrix(fit_rows), truth(fit_rows)
        wf = np.array([0.5 if r["simulated"] else 1.0 for r in fit_rows])
        final = fn()
        final.fit(Xf, yf, logisticregression__sample_weight=wf)
        oof = final.predict_proba(X)[:, 1]
    else:
        oof = group_oof(fn, X, y, groups, weights=weights)
    chosen, t_err = None, None
    for target in LADDER:
        t = threshold_for_precision(y[real], oof[real], target)
        if t is None:
            continue
        recall = float(((oof[real] >= t) & y[real]).sum() / y[real].sum())
        if recall >= args.min_recall:
            chosen, t_err = target, t
            break
    if t_err is None:
        raise SystemExit("No precision target reachable; v2.1 uses cadence_model.operating instead (no F1 fallback).")
    t_ok = min(threshold_for_npv(y[real], oof[real], args.npv) or 0.0, t_err)
    if args.fit_feats:
        m, n_fit = final, len(fit_rows)
    else:
        m, n_fit = fn(), len(rows)
        m.fit(X, y, logisticregression__sample_weight=weights)
    scaler, lr = m.steps[0][1], m.steps[1][1]
    scorer = {"kind": "logreg", "coef": lr.coef_[0].tolist(), "bias": float(lr.intercept_[0]),
              "mean": scaler.mean_.tolist(), "scale": scaler.scale_.tolist(),
              "threshold_error": t_err, "threshold_correct": t_ok, "precision_target": chosen,
              "npv_target": args.npv, "distortion_share": args.distortion_share,
              "fit_rows": int(n_fit), "fit_source": str(args.fit_feats or args.inner_feats),
              "threshold_source": str(args.inner_feats), "simulated": bool(args.simulate),
              "inner_heldout" if args.fit_feats else "inner_oof": {"error_precision": float(y[real][oof[real] >= t_err].mean()),
                            "error_recall": float(((oof[real] >= t_err) & y[real]).sum() / y[real].sum()),
                            "coverage": float(((oof[real] >= t_err) | (oof[real] < t_ok)).mean())}}
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "scorer.json").write_text(json.dumps(scorer, indent=2) + "\n")
    (args.out / "gates.json").write_text(args.gates.read_text())
    rel = [os.path.relpath(Path(p).resolve(), args.out.resolve()) for p in args.models.split(",")]
    (args.out / "bundle.json").write_text(json.dumps({"model_version": args.version, "models": rel}, indent=2) + "\n")
    print(json.dumps({k: v for k, v in scorer.items() if k not in ("coef", "mean", "scale")}, indent=1))


if __name__ == "__main__":
    main()
