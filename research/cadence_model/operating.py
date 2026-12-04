"""Choose the deployed scorer and per-class operating points (fix round, 2026-12-04).

Scorer: logistic regression fit on TRAIN-inner children only (recognizer never trained on them);
thresholds from speaker-grouped out-of-fold predictions. Velar/rhotic error thresholds are
calibrated on a speaker-disjoint half of UltraSuite SSD (product-like targeted single words) and
reported on the other half. No F1 fallback: a class whose precision target is unmet gets no
error verdicts. Named substitutes are allowed only for patterns whose identity precision against
SLT secondary scores reaches the identity target on the SSD calibration half.

    python -m cadence_model.operating FEATS_DIR OUT_SCORER.json REPORT.json
"""
import json
from pathlib import Path
import random
import sys

import numpy as np

from .mdd import group_oof, matrix, models, threshold_for_npv, truth
from .secondary import secondary_means

CLASSES = {
    "velar": ("K", "G", "NG"), "rhotic": ("R",), "lateral": ("L",),
    "sibilant": ("S", "Z", "SH", "ZH", "CH", "JH"), "non_sibilant_fricative": ("F", "V", "TH", "DH"),
    "stop": ("P", "B", "T", "D"), "other": ("M", "N", "W", "Y", "HH"),
}
SSD_CLASSES = ("velar", "rhotic")
PRECISION_TARGET = 0.85
IDENTITY_TARGET = 0.80
MIN_FLAGS = 10
NPV = 0.98
MAX_FALSE_ALARM = 0.03  # share of correctly produced JIBO inner targets (grouped OOF) called errors


def false_alarm_threshold(y, s, max_rate):
    """Lowest threshold at which at most max_rate of the correct items score >= t."""
    neg = np.sort(s[~y])[::-1]
    k = int(np.floor(max_rate * len(neg)))
    return float(neg[k]) + 1e-9 if k < len(neg) else 0.0
IDENTITY = {"fronting": {"K": ("T", "D", "DX"), "G": ("D", "T", "DX")}, "gliding": {"R": ("W",)}}


def phone_class(phone):
    return next((c for c, ps in CLASSES.items() if phone in ps), None)


def precision_threshold(y, s, target, min_flags=MIN_FLAGS):
    """Lowest threshold whose flagged set (s >= t) has precision >= target and >= min_flags flags."""
    order = np.argsort(-s)
    ys, ss = y[order], s[order]
    k = np.arange(1, len(ys) + 1)
    prec = np.cumsum(ys) / k
    idx = np.where((prec >= target) & (k >= min_flags))[0]
    if not len(idx):
        return None
    return float(ss[idx.max()])


def stats(y, s, t, lo=None):
    flag = s >= t if t is not None else np.zeros(len(s), bool)
    out = {"n": int(len(y)), "errors": int(y.sum()), "flagged": int(flag.sum()),
           "false_alarm_rate": round(float((flag & ~y).sum() / max((~y).sum(), 1)), 4),
           "precision": round(float(y[flag].mean()), 4) if flag.any() else None,
           "recall": round(float((flag & y).sum() / max(y.sum(), 1)), 4)}
    if lo is not None:
        ok = (s < lo) & ~flag
        out["correct_verdicts"] = int(ok.sum())
        out["correct_verdict_accuracy"] = round(float((~y[ok]).mean()), 4) if ok.any() else None
        out["coverage"] = round(float((flag | ok).mean()), 4)
    return out


def main():
    feats, out_scorer, out_report = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
    read = lambda p: [json.loads(l) for l in (feats / p).read_text().splitlines()]
    inner = [r for r in read("inner-feats.jsonl") if not r["function_word"] and not r["simulated"]]
    dev = [r for r in read("dev-feats.jsonl") if not r["function_word"] and not r["simulated"]]
    ssd = [r for r in read("ssd-feats.jsonl") if r["label_ssd"] != "ambiguous"]
    sec = secondary_means()
    corpus_of = {}
    from .ultrasuite import ssd_rows
    for r in ssd_rows():
        corpus_of[(r["utt"], r["word"])] = r["corpus"]
    for r in ssd:
        r["secondary"] = sec.get((corpus_of[(r["id"], r["word"])], r["id"], r["word"].lower(), r["phone"]))

    X, y = matrix(inner), truth(inner)
    groups = np.array([r["speaker"] for r in inner])
    fn = models()["logreg"]
    oof = group_oof(fn, X, y, groups)
    model = fn(); model.fit(X, y)
    p_dev = model.predict_proba(matrix(dev))[:, 1]
    p_ssd = model.predict_proba(matrix(ssd))[:, 1]
    y_dev = truth(dev)
    y_ssd = np.array([r["label_ssd"] == "error" for r in ssd])
    lo = threshold_for_npv(y, oof, NPV)

    speakers = sorted({r["speaker"] for r in ssd})
    random.Random(2026).shuffle(speakers)
    cal_spk = set(speakers[: len(speakers) // 2])
    cal = np.array([r["speaker"] in cal_spk for r in ssd])

    report = {"max_false_alarm_inner": MAX_FALSE_ALARM, "scorer": "logreg fit on TRAIN-inner (12 children), thresholds from grouped OOF / SSD calibration half",
              "precision_target": PRECISION_TARGET, "identity_target": IDENTITY_TARGET, "npv_target": NPV,
              "threshold_correct": lo, "ssd_calibration_speakers": sorted(cal_spk),
              "ssd_report_speakers": sorted(set(speakers) - cal_spk), "classes": {}}
    thresholds = {}
    for cname, phones in CLASSES.items():
        m_in = np.array([r["phone"] in phones for r in inner])
        m_dev = np.array([r["phone"] in phones for r in dev])
        entry = {"phones": phones}
        if cname in SSD_CLASSES:
            m_s = np.array([r["phone"] in phones for r in ssd])
            t_fa = false_alarm_threshold(y[m_in], oof[m_in], MAX_FALSE_ALARM)
            entry["threshold_false_alarm_inner"] = t_fa
            t = precision_threshold(y_ssd[m_s], p_ssd[m_s], PRECISION_TARGET)
            t = None if t is None else max(t, t_fa)
            entry["source"] = "ssd_all_speakers (deployed); held-out estimate by 2-fold speaker cross-calibration"
            entry["ssd_in_sample"] = stats(y_ssd[m_s], p_ssd[m_s], t, lo)
            cross_flag = np.zeros(len(ssd), bool)
            for a, b in ((cal, ~cal), (~cal, cal)):
                ta = precision_threshold(y_ssd[m_s & a], p_ssd[m_s & a], PRECISION_TARGET)
                ta = None if ta is None else max(ta, t_fa)
                entry.setdefault("fold_thresholds", []).append(ta)
                if ta is not None:
                    cross_flag |= m_s & b & (p_ssd >= ta)
            yy = y_ssd[m_s]
            cf = cross_flag[m_s]
            ok = (p_ssd[m_s] < lo) & ~cf
            entry["ssd_cross_calibrated"] = {
                "n": int(m_s.sum()), "errors": int(yy.sum()), "flagged": int(cf.sum()),
                "precision": round(float(yy[cf].mean()), 4) if cf.any() else None,
                "recall": round(float((cf & yy).sum() / yy.sum()), 4),
                "false_alarm_rate": round(float((cf & ~yy).sum() / max((~yy).sum(), 1)), 4),
                "correct_verdicts": int(ok.sum()),
                "correct_verdict_accuracy": round(float((~yy[ok]).mean()), 4) if ok.any() else None,
                "coverage": round(float((cf | ok).mean()), 4)}
            entry["_cross_flag_idx"] = [int(i) for i in np.where(cross_flag)[0]]
        else:
            t = precision_threshold(y[m_in], oof[m_in], PRECISION_TARGET)
            entry["source"] = "inner_oof"
        entry["threshold_error"] = t
        entry["inner_oof"] = stats(y[m_in], oof[m_in], t, lo)
        entry["jibo_dev"] = stats(y_dev[m_dev], p_dev[m_dev], t, lo)
        thresholds[cname] = t
        report["classes"][cname] = entry
    # overall JIBO DEV with per-class thresholds
    t_dev = np.array([thresholds[phone_class(r["phone"])] if thresholds[phone_class(r["phone"])] is not None
                      else np.inf for r in dev])
    flag = p_dev >= t_dev
    ok = (p_dev < lo) & ~flag
    report["jibo_dev_overall"] = {"targets": len(dev), "errors": int(y_dev.sum()), "error_verdicts": int(flag.sum()),
                                  "error_precision": round(float(y_dev[flag].mean()), 4) if flag.any() else None,
                                  "error_recall": round(float((flag & y_dev).sum() / y_dev.sum()), 4),
                                  "correct_verdicts": int(ok.sum()),
                                  "correct_verdict_accuracy": round(float((~y_dev[ok]).mean()), 4),
                                  "coverage": round(float((flag | ok).mean()), 4)}
    # identity precision (substitute + pattern) on SSD
    allowed = {}
    cross_idx = set()
    for c in SSD_CLASSES:
        cross_idx |= set(report["classes"][c].pop("_cross_flag_idx", []))
    for pat, spec in IDENTITY.items():
        res = {}
        for name, pool in (("cross_calibrated", sorted(cross_idx)),
                           ("in_sample_deployed", [i for i, r in enumerate(ssd)
                                                   if thresholds[phone_class(r["phone"])] is not None
                                                   and p_ssd[i] >= thresholds[phone_class(r["phone"])]])):
            idx = [i for i in pool if ssd[i]["phone"] in spec and ssd[i]["best_alt"] in spec[ssd[i]["phone"]]]
            conf = [ssd[i]["secondary"] is not None and ssd[i]["secondary"] >= 4 for i in idx]
            err = [ssd[i]["label_ssd"] == "error" for i in idx]
            res[name] = {"named": len(idx), "secondary_ge4": int(sum(conf)),
                         "identity_precision": round(float(np.mean(conf)), 4) if idx else None,
                         "error_precision_of_named": round(float(np.mean(err)), 4) if idx else None}
        c = res["cross_calibrated"]
        res["allowed"] = bool(c["identity_precision"] is not None and c["named"] >= MIN_FLAGS
                              and c["identity_precision"] >= IDENTITY_TARGET)
        report.setdefault("identity", {})[pat] = res
        if res["allowed"]:
            allowed[pat] = {k: list(v) for k, v in spec.items()}
    scaler, lr = model.steps[0][1], model.steps[1][1]
    scorer = {"kind": "logreg", "coef": lr.coef_[0].tolist(), "bias": float(lr.intercept_[0]),
              "mean": scaler.mean_.tolist(), "scale": scaler.scale_.tolist(),
              "threshold_correct": lo, "classes": {c: {"phones": list(CLASSES[c]), "threshold_error": thresholds[c]}
                                                   for c in CLASSES},
              "named_patterns": allowed, "precision_target": PRECISION_TARGET, "npv_target": NPV,
              "fit": "TRAIN-inner, 12 children, content-word consonants, no simulated/synthetic rows"}
    out_scorer.write_text(json.dumps(scorer, indent=2) + "\n")
    out_report.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({k: v for k, v in report.items() if k not in ("ssd_calibration_speakers", "ssd_report_speakers")}, indent=1))


if __name__ == "__main__":
    main()
