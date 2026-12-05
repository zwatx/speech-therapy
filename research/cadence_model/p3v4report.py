"""Phase-3 v4-candidate report from operating_v4 outputs (scorer-level, no gates).

    python -m cadence_model.p3v4report OP_DIR [OP_DIR ...] --out OUT.md

For each operating directory: development OOF rows (per source), SpeechOcean SO-B (held out of
fitting and selection; second look after the v3 baseline) and phase-2 TEST (consumed: descriptive
only). Single-try verdicts use each class's ``threshold_error``; sessions use the primary k-of-n
rule and its per-class threshold, simulated as in operating_v4 (different words, same child).
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path

import numpy as np

from .operating_v3 import read
from .operating_v4 import P3F, SESSIONS_PER_CHILD, ppv
from .p2eval import GROUPS, group_of, wilson


def truth_rows(name):
    if name == "so-B":
        return [r for r in read(P3F / "so-feats.jsonl") if r["so_split"] == "B"]
    rows = read(P3F / "test-feats.jsonl")
    for r in rows:
        r["truth"] = "error" if r["label"] != "correct" else "correct"
    return rows


def single(rows, s, classes):
    out = {}
    for g in ["all", *GROUPS]:
        m = np.array([g == "all" or group_of(r["phone"]) == g for r in rows])
        thr = np.array([classes[group_of(r["phone"])]["threshold_error"] or np.inf for r in rows])
        fl = (s >= thr) & m
        tr = np.array([r["truth"] for r in rows])
        tp = int((fl & (tr == "error")).sum())
        n = int(fl.sum())
        ok = m & (tr == "correct")
        out[g] = {"targets": int(m.sum()), "errors": int((m & (tr == "error")).sum()), "flags": n,
                  "precision": round(tp / n, 4) if n else None, "ci95": wilson(tp, n),
                  "precision_lenient": round(int((fl & (tr != "correct")).sum()) / n, 4) if n else None,
                  "recall": round(tp / max(int((m & (tr == "error")).sum()), 1), 4),
                  "false_errors": int((fl & ok).sum()), "correct": int(ok.sum()),
                  "false_error_rate": round(int((fl & ok).sum()) / max(int(ok.sum()), 1), 5)}
    return out


def sessions(rows, s, rules, seed=11):
    rng = np.random.default_rng(seed)
    by = defaultdict(list)
    for i, r in enumerate(rows):
        g = group_of(r["phone"])
        if g in rules:
            by[(r["speaker"], g)].append(i)
    tr = np.array([r["truth"] for r in rows])
    out = {}
    for g, rule in rules.items():
        k, n, t = rule["k"], rule["n"], rule["threshold"]
        stats = {"sessions": 0, "flagged": 0, "flag_erring": 0, "flag_mixed": 0, "flag_correct": 0,
                 "erring": 0, "correct": 0, "children_flagged": set()}
        for (spk, gg), idx in by.items():
            if gg != g or len(idx) < n:
                continue
            idx = np.array(idx)
            for _ in range(SESSIONS_PER_CHILD):
                sel = rng.choice(idx, n, replace=False)
                ne = int((tr[sel] == "error").sum())
                kind = "erring" if ne >= n / 2 else "correct" if (tr[sel] == "correct").all() else "mixed"
                flag = int((s[sel] >= t).sum()) >= k
                stats["sessions"] += 1
                stats[kind] = stats.get(kind, 0) + 1
                if flag:
                    stats["flagged"] += 1
                    stats[f"flag_{kind}"] += 1
                    stats["children_flagged"].add(spk)
        f = stats["flagged"]
        stats["children_flagged"] = len(stats["children_flagged"])
        stats["precision_erring"] = round(stats["flag_erring"] / f, 4) if f else None
        stats["precision_not_correct"] = round((f - stats["flag_correct"]) / f, 4) if f else None
        stats["recall_erring"] = round(stats["flag_erring"] / stats["erring"], 4) if stats["erring"] else None
        stats["false_flag_rate_correct"] = round(stats["flag_correct"] / stats["correct"], 5) if stats["correct"] else None
        out[g] = stats
    return out


def fmt(x):
    return "–" if x is None else f"{100 * x:.1f}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dirs", nargs="+", type=Path)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    md = []
    for d in a.dirs:
        scorer = json.loads((d / "scorer.json").read_text())
        op = json.loads((d / "operating.json").read_text())
        classes, rules = scorer["classes"], scorer.get("session_rules", {})
        rep = {"recipe": op["recipe"], "auc_oof": op["auc_oof"]}
        md += [f"## {d.name}", "", f"Recipe: `{json.dumps(op['recipe']['broad_weight'])}` broad weight, SO-A in fit: "
               f"{op['recipe']['so_a_in_fit']}. OOF AUC: {op['auc_oof']}", "",
               "### Development operating points (P4, OOF)", "",
               "| class | threshold | dev TPR | FPR by typical source | PPV@10% | PPV@5/20/50% | CAL precision |",
               "|---|---:|---:|---|---:|---|---:|"]
        for g, c in op["classes"].items():
            if c.get("threshold_error") is None:
                md.append(f"| {g} | – ({c.get('reason')}; best PPV@10% {c.get('best_ppv')}, TPR {c.get('best_tpr')}) | | "
                          f"{c.get('best_fpr', '')} | | | |")
                continue
            pc = c["ppv_curve"]
            md.append(f"| {g} | {c['threshold_error']:.3f} | {fmt(c['tpr'])} | "
                      + ", ".join(f"{k} {100 * v:.2f}%" for k, v in c["fpr"].items())
                      + f" | {fmt(c['ppv_at_0_10'])} | {fmt(pc['0.05'])} / {fmt(pc['0.2'])} / {fmt(pc['0.5'])} | "
                      f"{fmt(c['cal_precision'])} ({c['cal_flags']}) |")
        md += ["", "### Session rules (P5, development)", "",
               "| rule | class | chosen per-try threshold (typical FPR quantile) | session TPR | session FPR by source | session PPV@10% | children |",
               "|---|---|---|---:|---|---:|---:|"]
        for key, per in op["sessions"].items():
            for g, res in per.items():
                ch = res["chosen"]
                if ch is None:
                    best = max((r for r in res["grid"] if r["ppv_at_0_10"] is not None),
                               key=lambda r: r["ppv_at_0_10"], default=None)
                    if best is not None and key == "3of4":
                        md.append(f"| {key} | {g} | none (best: q {best['fpr_quantile']}, PPV {fmt(best['ppv_at_0_10'])}, "
                                  f"TPR {fmt(best['tpr'])}, children {best['children_flagged']}) | | | | |")
                    continue
                md.append(f"| {key} | {g} | {ch['threshold']:.3f} ({ch['fpr_quantile']}) | {fmt(ch['tpr'])} | "
                          + ", ".join(f"{k} {100 * v:.2f}%" for k, v in ch["fpr"].items())
                          + f" | {fmt(ch['ppv_at_0_10'])} | {ch['children_flagged']} |")
        for name in ("so-B", "test"):
            rows = truth_rows(name)
            s = np.load(d / f"{name}-scores.npy")
            st = single(rows, s, classes)
            se = sessions(rows, s, rules)
            rep[name] = {"single": st, "sessions": se}
            label = "SpeechOcean SO-B (held out; second look)" if name == "so-B" else \
                "Phase-2 TEST (CONSUMED: descriptive only, not used for any choice)"
            md += ["", f"### {label}: single try, scorer level (no gates or word match)", "",
                   "| class | targets (errors) | flags | precision (Wilson) | lenient | recall | false errors on correct |",
                   "|---|---|---:|---|---:|---:|---|"]
            for g, x in st.items():
                if not x["targets"]:
                    continue
                ci = x["ci95"]
                md.append(f"| {g} | {x['targets']} ({x['errors']}) | {x['flags']} | {fmt(x['precision'])}"
                          + (f" ({fmt(ci[0])}–{fmt(ci[1])})" if ci else "") +
                          f" | {fmt(x['precision_lenient'])} | {fmt(x['recall'])} | {x['false_errors']}/{x['correct']} "
                          f"= {100 * x['false_error_rate']:.2f}% |")
            if se:
                md += ["", f"Sessions ({name}, primary rule):", "",
                       "| class | sessions (erring / correct) | flagged | flagged that are erring | not all-correct | "
                       "recall of erring | false flags on all-correct | children flagged |",
                       "|---|---|---:|---:|---:|---:|---:|---:|"]
                for g, x in se.items():
                    ffr = x["false_flag_rate_correct"]
                    ffr_s = "–" if ffr is None else f"{100 * ffr:.2f}%"
                    md.append(f"| {g} | {x['sessions']} ({x['erring']} / {x['correct']}) | {x['flagged']} | "
                              f"{fmt(x['precision_erring'])} | {fmt(x['precision_not_correct'])} | {fmt(x['recall_erring'])} | "
                              f"{ffr_s} | {x['children_flagged']} |")
        (d / "report.json").write_text(json.dumps(rep, indent=2, default=str) + "\n")
        md.append("")
    Path(a.out).write_text("\n".join(md) + "\n")
    print("\n".join(md))


if __name__ == "__main__":
    main()
