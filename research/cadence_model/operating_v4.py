"""Phase-3 (v4 candidate) scorer, prevalence-aware thresholds and multi-try session rules.

    python -m cadence_model.operating_v4 OUT_DIR [--broad-weight 0.2] [--no-so-fit] [--version V]

Pre-registered in ``work/cadence-rebuild-20261204/phase3/STATUS.md`` (P3–P5). Inputs, all from the
A-ep8 recognizer: phase-2 ``gfta-feats.jsonl``/``cal-feats.jsonl``/``inner-feats.jsonl``
(``phase2/eval/v2.1``) and phase-3 ``so-feats.jsonl``/``test-feats.jsonl`` (``phase3/feats``).

* Fit rows: GFTA (v3 exclusions), JIBO inner content words, CAL and SpeechOcean SO-A (primary
  errors vs unanimous correct; ambiguous dropped). GFTA broad-transcription "correct" labels on
  S, Z, R, L get ``--broad-weight``. Child-grouped 5-fold OOF scores for every fit row; rows of fit
  children that are not themselves fitted (SO-A ambiguous) are scored by their child's fold model.
* P4 single-try threshold per class: lowest t with PPV at prevalence 0.10 >= 0.90, where TPR pools
  CAL + SO-A + JIBO-inner errors and FPR is the max over typical sources (JIBO inner, GFTA TD ages
  6–12, SO-A unanimous correct, Torrington Eaton CAL correct; >= 100 correct targets of the class);
  >= 20 true flags; v3 rules still hold (CAL precision >= 0.88, JIBO inner false errors <= 3%).
* P5 sessions: n tries of one class by one child (different words), flag when >= k tries reach
  t_s; t_s from a grid of pooled typical-speech FPR quantiles; session PPV at prevalence 0.10 >= 0.90
  with flagged erring sessions from >= 5 development children.
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path

import numpy as np

from .mdd import matrix
from .operating_v3 import GBDT, fa_threshold, fold_ids, npv_threshold, read, NPV_CAL, NPV_INNER
from .p2eval import GROUPS, group_of, wilson

REPO = Path(__file__).resolve().parents[2]
WS = REPO / "work/cadence-rebuild-20261204"
P2F = WS / "phase2/eval/v2.1"
P3F = WS / "phase3/feats"
PI = 0.10
PPV_TARGET = 0.90
MIN_TRUE_FLAGS = 20
CAL_PRECISION = 0.88
MIN_SOURCE_NEG = 100
SESSION_RULES = [(2, 3), (3, 4), (3, 5), (4, 6)]  # (k, n)
PRIMARY_RULE = (3, 4)
SESSION_FPR_GRID = (0.05, 0.02, 0.01, 0.005)  # lowest threshold first
SESSIONS_PER_CHILD = 200
MIN_SESSION_CHILDREN = 5
DISTORTION_PRONE = {"S", "Z", "R", "L"}
ERR_SOURCES = ("cal", "so-A", "inner")
TYPICAL_SOURCES = ("inner", "gfta-td", "so-A", "cal-te")


def load(no_so_fit=False):
    gfta_meta = {}
    for line in (WS / "phase2/cache/gfta.jsonl").read_text().splitlines():
        r = json.loads(line)
        gfta_meta[r["id"]] = (r["narrow_transcription"], r["group"], r.get("age"))
    gfta = read(P2F / "gfta-feats.jsonl")
    for r in gfta:
        narrow, group, age = gfta_meta[r["id"]]
        r["_src"] = "gfta"
        r["narrow"] = narrow
        r["typical"] = group == "TDChildrenandAdults" and age is not None and 6 <= age < 13
    inner = [r for r in read(P2F / "inner-feats.jsonl") if not r["function_word"] and not r["simulated"]]
    for r in inner:
        r["_src"] = "inner"
    cal = read(P2F / "cal-feats.jsonl")
    for r in cal:
        r["_src"] = "cal"
    so = read(P3F / "so-feats.jsonl")
    for r in so:
        r["_src"] = f"so-{r['so_split']}"
    fit = gfta + inner + cal + [r for r in so if r["_src"] == "so-A" and r["truth"] != "ambiguous" and not no_so_fit]
    so_rest = [r for r in so if not (r["_src"] == "so-A" and r["truth"] != "ambiguous" and not no_so_fit)]
    test = read(P3F / "test-feats.jsonl")
    for r in test:
        r["_src"] = "test"
    return fit, so_rest, test


def y_of(rows):
    return np.array([r["label"] != "correct" for r in rows])


def weights(rows, broad_weight):
    return np.array([broad_weight if (r["_src"] == "gfta" and not r["narrow"] and r["phone"] in DISTORTION_PRONE
                                      and r["label"] == "correct") else 1.0 for r in rows])


def fit_gbdt(X, y, w):
    from sklearn.ensemble import HistGradientBoostingClassifier
    return HistGradientBoostingClassifier(random_state=0, **GBDT).fit(X, y, sample_weight=w)


def source_masks(rows):
    """Boolean masks for the P4/P5 sources over scored dev rows."""
    src = np.array([r["_src"] for r in rows])
    y = np.array([r.get("truth", "error" if r["label"] != "correct" else "correct") for r in rows])
    corpus = np.array([r.get("corpus", "") for r in rows])
    typical = np.array([bool(r.get("typical")) for r in rows])
    ok = y == "correct"
    err = y == "error"
    return {
        "err:cal": (src == "cal") & err, "err:so-A": (src == "so-A") & err, "err:inner": (src == "inner") & err,
        "neg:inner": (src == "inner") & ok, "neg:gfta-td": (src == "gfta") & typical & ok,
        "neg:so-A": (src == "so-A") & ok, "neg:cal-te": (src == "cal") & (corpus == "torrington-eaton-pnt") & ok,
    }


def ppv(tpr, fpr, pi=PI):
    d = pi * tpr + (1 - pi) * fpr
    return np.where(d > 0, pi * tpr / np.maximum(d, 1e-300), np.nan)


def single_try(g, s, masks, groups, s_cal, y_cal, g_cal, s_in, y_in, g_in):
    mg = groups == g
    err = mg & (masks["err:cal"] | masks["err:so-A"] | masks["err:inner"])
    if err.sum() < MIN_TRUE_FLAGS:
        return {"threshold_error": None, "reason": f"only {int(err.sum())} development errors"}
    cand = np.unique(s[mg])
    se = np.sort(s[err])
    tp = len(se) - np.searchsorted(se, cand, side="left")
    tpr = tp / len(se)
    fprs, used = {}, []
    for src in TYPICAL_SOURCES:
        m = mg & masks[f"neg:{src}"]
        if m.sum() >= MIN_SOURCE_NEG:
            sn = np.sort(s[m])
            fprs[src] = (len(sn) - np.searchsorted(sn, cand, side="left")) / len(sn)
            used.append(src)
    if not used:
        return {"threshold_error": None, "reason": "no typical source with >= 100 correct targets"}
    fpr = np.max(np.stack([fprs[k] for k in used]), 0)
    pv = ppv(tpr, fpr)
    # v3 rules: CAL precision >= 0.88 at t, JIBO-inner false errors <= 3%
    mc = g_cal == g
    sc = np.sort(s_cal[mc])
    order = np.argsort(s_cal[mc])
    ys = y_cal[mc][order]
    cum_tp = np.cumsum(ys[::-1])[::-1]  # errors with score >= sorted[j]
    idx = np.searchsorted(sc, cand, side="left")
    n_fl = len(sc) - idx
    tp_cal = np.where(idx < len(sc), cum_tp[np.minimum(idx, len(sc) - 1)], 0)
    cal_prec = np.where(n_fl > 0, tp_cal / np.maximum(n_fl, 1), 0)
    mi = g_in == g
    t_fa = fa_threshold(y_in[mi], s_in[mi]) if mi.sum() >= 30 else -np.inf
    ok = (pv >= PPV_TARGET) & (tp >= MIN_TRUE_FLAGS) & (cal_prec >= CAL_PRECISION) & (n_fl >= 20) & (cand >= t_fa)
    out = {"sources": used, "dev_errors": int(len(se))}
    if not ok.any():
        best = int(np.nanargmax(np.where(tp >= MIN_TRUE_FLAGS, pv, -1)))
        out.update(threshold_error=None, reason="no threshold meets P4",
                   best_ppv=round(float(pv[best]), 4), best_at=float(cand[best]), best_tpr=round(float(tpr[best]), 4),
                   best_fpr={k: round(float(fprs[k][best]), 5) for k in used})
        return out
    j = int(np.where(ok)[0].min())
    out.update(threshold_error=float(cand[j]), tpr=round(float(tpr[j]), 4), true_flags=int(tp[j]),
               fpr={k: round(float(fprs[k][j]), 5) for k in used}, ppv_at_0_10=round(float(pv[j]), 4),
               ppv_curve={str(p): round(float(ppv(tpr[j], fpr[j], p)), 4) for p in (0.05, 0.10, 0.20, 0.50)},
               cal_precision=round(float(cal_prec[j]), 4), cal_flags=int(n_fl[j]))
    return out


# ------------------------------------------------------------------ sessions
def session_kth(scores, n, rng, per_child=SESSIONS_PER_CHILD):
    """Sample sessions of n tries; return (kth-largest score for k=1..n per session, error count)."""
    s, y = scores
    if len(s) < n:
        return np.zeros((0, n)), np.zeros(0, int)
    idx = np.stack([rng.choice(len(s), n, replace=False) for _ in range(per_child)])
    ss = -np.sort(-s[idx], 1)
    return ss, y[idx].sum(1)


def session_tables(rows, s, groups, masks, n, seed=3):
    """Per class: dict source -> list of (child, kth array, n_err) for dev-error and typical sources."""
    rng = np.random.default_rng(seed)
    spk_arr = np.array([r["speaker"] for r in rows])
    tables = defaultdict(dict)
    src_arr = np.array([r["_src"] for r in rows])
    corpus = np.array([r.get("corpus", "") for r in rows])
    typical = np.array([bool(r.get("typical")) for r in rows])
    truth = np.array([r.get("truth", "error" if r["label"] != "correct" else "correct") for r in rows])
    base = {"cal": src_arr == "cal", "so-A": src_arr == "so-A", "inner": src_arr == "inner",
            "gfta-td": (src_arr == "gfta") & typical, "cal-te": (src_arr == "cal") & (corpus == "torrington-eaton-pnt")}
    for g in GROUPS:
        mg = groups == g
        for name, m in base.items():
            mm = m & mg
            out = []
            for c in sorted(set(spk_arr[mm])):
                k = mm & (spk_arr == c)
                # errors count toward an erring session; an ambiguous try keeps a session from
                # being "all correct" (it is then mixed)
                y = (truth[k] == "error").astype(int) + 100 * (truth[k] == "ambiguous")
                kth, ne = session_kth((s[k], y), n, rng)
                if len(ne):
                    out.append((c, kth, ne))
            tables[g][name] = out
    return tables


def session_rates(entries, n, k, t, kind):
    """kind 'err': erring sessions (>= n/2 errors); 'ok': all-correct sessions (0 errors).
    Returns (rate, sessions, children with >= 1 flagged session of that kind)."""
    flags = tot = 0
    children = set()
    for c, kth, ne in entries:
        m = (ne % 100) >= n / 2 if kind == "err" else ne == 0  # ne = errors + 100 * ambiguous
        if not m.any():
            continue
        f = kth[m, k - 1] >= t
        flags += int(f.sum()); tot += int(m.sum())
        if f.any():
            children.add(c)
    return (flags / tot if tot else None), tot, children


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out", type=Path)
    ap.add_argument("--broad-weight", type=float, default=0.2)
    ap.add_argument("--no-so-fit", action="store_true")
    ap.add_argument("--version", default="cadence-phone-v4-candidate")
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    fit, so_rest, test = load(a.no_so_fit)
    X, y, w = matrix(fit), y_of(fit), weights(fit, a.broad_weight)
    spk = [r["speaker"] for r in fit]
    folds = fold_ids(spk)
    fold_of = dict(zip(spk, folds))
    oof = np.zeros(len(y))
    models = []
    for k in range(5):
        tr = folds != k
        m = fit_gbdt(X[tr], y[tr], w[tr])
        oof[~tr] = m.predict_proba(X[~tr])[:, 1]
        models.append(m)
    final = fit_gbdt(X, y, w)
    # dev rows = fit rows + SO-A rows not fitted (ambiguous, or all SO-A when --no-so-fit), OOF-scored
    so_a_rest = [r for r in so_rest if r["_src"] == "so-A"]
    s_extra = np.zeros(len(so_a_rest))
    if so_a_rest:
        Xe = matrix(so_a_rest)
        for i, r in enumerate(so_a_rest):
            f = fold_of.get(r["speaker"])
            s_extra[i] = (models[f] if f is not None else final).predict_proba(Xe[i:i + 1])[:, 1][0]
    dev = fit + so_a_rest
    s = np.concatenate([oof, s_extra])
    for r in dev:
        if r["_src"] != "so-A":
            r.setdefault("truth", "error" if r["label"] != "correct" else "correct")
    groups = np.array([group_of(r["phone"]) for r in dev])
    masks = source_masks(dev)
    src = np.array([r["_src"] for r in dev])
    cal_m, in_m = src == "cal", src == "inner"
    s_cal, y_cal, g_cal = s[cal_m], y_of([r for r, m in zip(dev, cal_m) if m]), groups[cal_m]
    s_in, y_in, g_in = s[in_m], y_of([r for r, m in zip(dev, in_m) if m]), groups[in_m]
    from sklearn.metrics import roc_auc_score
    rep = {"recipe": {"broad_weight": a.broad_weight, "so_a_in_fit": not a.no_so_fit, "fit_rows": len(fit),
                      "down_weighted_rows": int((w < 1).sum()), "gbdt": GBDT},
           "auc_oof": {}, "classes": {}, "sessions": {}}
    for name, m in (("cal", cal_m), ("inner", in_m), ("so-A", (src == "so-A"))):
        tr = np.array([r["truth"] for r in dev])
        mm = m & (tr != "ambiguous")
        rep["auc_oof"][name] = round(float(roc_auc_score(tr[mm] == "error", s[mm])), 4)
    classes = {}
    pooled_ok_inner = npv_threshold(y_in, s_in, NPV_INNER) or 0.0
    for g, phones in GROUPS.items():
        st = single_try(g, s, masks, groups, s_cal, y_cal, g_cal, s_in, y_in, g_in)
        mc, mi = g_cal == g, g_in == g
        ok_c = npv_threshold(y_cal[mc], s_cal[mc], NPV_CAL) if mc.sum() >= 50 else None
        ok_i = npv_threshold(y_in[mi], s_in[mi], NPV_INNER) if mi.sum() >= 50 else pooled_ok_inner
        t_ok = min(t for t in (ok_c, ok_i, 0.5) if t is not None)
        if st["threshold_error"] is not None:
            t_ok = min(t_ok, st["threshold_error"])
        classes[g] = {"phones": list(phones), "threshold_error": st["threshold_error"], "threshold_correct": t_ok}
        rep["classes"][g] = st
    # sessions (P5)
    session_rules = {}
    for k_, n_ in SESSION_RULES:
        tabs = session_tables(dev, s, groups, masks, n_)
        key = f"{k_}of{n_}"
        rep["sessions"][key] = {}
        for g in GROUPS:
            mg = groups == g
            neg_pool = s[mg & (masks["neg:inner"] | masks["neg:gfta-td"] | masks["neg:so-A"] | masks["neg:cal-te"])]
            res = {"grid": []}
            chosen = None
            for q in SESSION_FPR_GRID:
                if not len(neg_pool):
                    break
                t = float(np.quantile(neg_pool, 1 - q))
                err_entries = [e for src_ in ERR_SOURCES for e in tabs[g][src_]]
                tpr, n_err_s, kids = session_rates(err_entries, n_, k_, t, "err")
                fprs = {}
                for src_ in TYPICAL_SOURCES:
                    m_ = mg & masks[f"neg:{src_}"]
                    if m_.sum() >= MIN_SOURCE_NEG:
                        fprs[src_] = session_rates(tabs[g][src_], n_, k_, t, "ok")[0]
                fprs = {kk: v for kk, v in fprs.items() if v is not None}
                fpr = max(fprs.values()) if fprs else None
                pv = float(ppv(tpr, fpr)) if tpr is not None and fpr is not None else None
                row = {"fpr_quantile": q, "threshold": t, "tpr": None if tpr is None else round(tpr, 4),
                       "erring_sessions": n_err_s, "children_flagged": len(kids),
                       "fpr": {kk: round(v, 5) for kk, v in fprs.items()}, "ppv_at_0_10": None if pv is None else round(pv, 4)}
                res["grid"].append(row)
                if chosen is None and pv is not None and pv >= PPV_TARGET and len(kids) >= MIN_SESSION_CHILDREN:
                    chosen = row
            res["chosen"] = chosen
            rep["sessions"][key][g] = res
            if (k_, n_) == PRIMARY_RULE and chosen is not None:
                session_rules[g] = {"k": k_, "n": n_, "threshold": chosen["threshold"]}
    rep["session_rules"] = session_rules
    from .gbdt_json import export
    scorer = {"kind": "gbdt", "gbdt": export(final), "params": GBDT, "classes": classes,
              "threshold_correct": pooled_ok_inner, "named_patterns": {}, "omission_phones": [],
              "identity_requires_free_agreement": False, "precision_target": PPV_TARGET,
              "operating_prevalence": PI, "session_rules": session_rules,
              "fit": "GFTA (broad S/Z/R/L correct weight %.2f) + JIBO inner + CAL%s, child-OOF" %
                     (a.broad_weight, "" if a.no_so_fit else " + SpeechOcean SO-A"),
              "version": a.version}
    (a.out / "scorer.json").write_text(json.dumps(scorer, indent=2) + "\n")
    (a.out / "operating.json").write_text(json.dumps(rep, indent=2) + "\n")
    # scores for later reports: dev (OOF), SO-B and TEST (final model)
    so_b = [r for r in so_rest if r["_src"] == "so-B"]
    np.save(a.out / "dev-scores.npy", s)
    (a.out / "dev-index.jsonl").write_text("".join(json.dumps({"id": r["id"], "phone": r["phone"], "src": r["_src"],
                                                               "speaker": r["speaker"], "truth": r["truth"],
                                                               "corpus": r.get("corpus"), "typical": bool(r.get("typical"))}) + "\n"
                                                   for r in dev))
    for name, rows in (("so-B", so_b), ("test", test)):
        sc = final.predict_proba(matrix(rows))[:, 1]
        np.save(a.out / f"{name}-scores.npy", sc)
    short = {g: {"t_err": c["threshold_error"], **({k: rep["classes"][g][k] for k in ("tpr", "fpr", "ppv_at_0_10")}
                                                   if c["threshold_error"] is not None else
                                                   {k: rep["classes"][g].get(k) for k in ("reason", "best_ppv", "best_tpr", "best_fpr")})}
             for g, c in classes.items()}
    print(json.dumps({"recipe": rep["recipe"], "auc_oof": rep["auc_oof"], "classes": short,
                      "session_rules": session_rules}, indent=1))


if __name__ == "__main__":
    main()
