"""Compact view of an operating_v3 report: python -m cadence_model.p2show OUT_DIR/operating.json"""
import json, sys
r = json.load(open(sys.argv[1]))
print("fit:", r["fit"], "| AUC", r["auc"])
print(f"{'class':18s} {'n':>5s} {'err':>5s} {'auc':>6s} {'t_prec':>7s} {'t_fa':>7s} {'flag':>5s} {'P':>6s} {'R':>6s} {'okAcc':>6s} {'cov':>6s} {'inFA':>6s}")
for g, c in r["classes"].items():
    cal = c["cal"]
    f = lambda v: "-" if v is None else (f"{v:.3f}" if isinstance(v, float) else str(v))
    print(f"{g:18s} {cal['n']:5d} {cal['errors']:5d} {f(c['cal_auc']):>6s} {f(c['threshold_precision_cal']):>7s} "
          f"{f(c['threshold_false_error_inner']):>7s} {cal['flagged']:5d} {f(cal['precision']):>6s} {f(cal['recall']):>6s} "
          f"{f(cal['correct_verdict_accuracy']):>6s} {f(cal['coverage']):>6s} {f(c['inner_oof']['false_error_rate']):>6s}")
ids = {k: v for k, v in r["identity"].items() if v["n"] >= 10}
print("identity (n>=10):", {k: (v["n"], v["precision"], v["allowed"]) for k, v in ids.items()})
print("cross-half estimate:", {g: (v["flagged"], v["precision"], v["recall"]) for g, v in r.get("cal_cross_estimate", {}).items() if v["flagged"]})
