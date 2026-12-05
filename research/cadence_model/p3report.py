"""Phase-3 reports on SpeechOcean end-to-end predictions (phase3/STATUS.md P1).

    python -m cadence_model.p3report so PRED_DIR [PRED_DIR ...] --out OUT.md

Truth per target: ``correct`` (all 5 raters 2), ``error`` (>= 3 raters < 2), ``ambiguous``.
Primary precision counts ambiguous targets as non-errors; lenient precision counts any rater < 2
as an error. False-error rate uses only unanimous-correct targets.
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path

import numpy as np

from .lexicon import FUNCTION_WORDS
from .p2eval import ERR, GROUPS, group_of, wilson


def read(p):
    return [json.loads(l) for l in Path(p).read_text().splitlines() if l]


def cluster_ci(items, num, den, n_boot=2000, seed=7):
    """Child-cluster percentile bootstrap of sum(num)/sum(den)."""
    by = defaultdict(lambda: [0, 0])
    for i in items:
        by[i["speaker"]][0] += num(i)
        by[i["speaker"]][1] += den(i)
    arr = np.array(list(by.values()), dtype=float)
    if arr[:, 1].sum() == 0:
        return None
    rng = np.random.default_rng(seed)
    vals = []
    for _ in range(n_boot):
        s = arr[rng.integers(0, len(arr), len(arr))].sum(0)
        if s[1] > 0:
            vals.append(s[0] / s[1])
    return [round(float(np.percentile(vals, 2.5)), 4), round(float(np.percentile(vals, 97.5)), 4)]


def summarize(items):
    err = [i for i in items if i["pred"] in ERR]
    ok = [i for i in items if i["pred"] == "correct"]
    tp = sum(i["truth"] == "error" for i in err)
    tp_len = sum(i["truth"] != "correct" for i in err)
    n_err = sum(i["truth"] == "error" for i in items)
    n_ok = sum(i["truth"] == "correct" for i in items)
    fe = sum(i["truth"] == "correct" for i in err)
    return {"targets": len(items), "errors": n_err, "ambiguous": sum(i["truth"] == "ambiguous" for i in items),
            "correct": n_ok, "error_verdicts": len(err),
            "precision": round(tp / len(err), 4) if err else None, "precision_ci95": wilson(tp, len(err)),
            "precision_cluster_ci95": cluster_ci(items, lambda i: i["pred"] in ERR and i["truth"] == "error",
                                                 lambda i: i["pred"] in ERR) if err else None,
            "precision_lenient": round(tp_len / len(err), 4) if err else None,
            "recall": round(tp / n_err, 4) if n_err else None,
            "false_error_rate": round(fe / n_ok, 5) if n_ok else None, "false_errors": fe,
            "false_error_ci95": wilson(fe, n_ok),
            "correct_verdicts": len(ok),
            "correct_verdict_accuracy": round(sum(i["truth"] == "correct" for i in ok) / len(ok), 4) if ok else None,
            "correct_verdict_accuracy_lenient": round(sum(i["truth"] != "error" for i in ok) / len(ok), 4) if ok else None,
            "coverage": round((len(err) + len(ok)) / len(items), 4) if items else None,
            "gate_rejected": round(sum(i["gate"] is not None for i in items) / len(items), 4) if items else None,
            "word_match_rejected": round(sum(i["gate"] is None and not i["matched"] for i in items) / len(items), 4)
            if items else None}


def views(items):
    out = {"all": summarize(items)}
    for s in "AB":
        out[f"so-{s}"] = summarize([i for i in items if i["so_split"] == s])
    content = [i for i in items if i["word"] not in FUNCTION_WORDS]
    out["content-words"] = summarize(content)
    for g in GROUPS:
        sub = [i for i in items if group_of(i["expected"]) == g]
        out[f"group:{g}"] = summarize(sub)
        out[f"group:{g}:content"] = summarize([i for i in sub if i["word"] not in FUNCTION_WORDS])
    return out


def fmt(x, pct=True, nd=1):
    if x is None:
        return "–"
    return f"{100 * x:.{nd}f}" if pct else str(x)


def table(name, rep):
    lines = [f"### {name}", "",
             "| view | targets (errors / ambiguous) | error verdicts | precision (Wilson 95%) | child-cluster 95% | "
             "lenient precision | recall | false errors on correct | correct-verdict acc. | coverage | gate / WM rejected |",
             "|---|---|---:|---|---|---:|---:|---|---:|---:|---|"]
    for k, s in rep.items():
        if not s["targets"]:
            continue
        ci = s["precision_ci95"]
        cc = s["precision_cluster_ci95"]
        lines.append(
            f"| {k} | {s['targets']} ({s['errors']} / {s['ambiguous']}) | {s['error_verdicts']} | "
            f"{fmt(s['precision'])}" + (f" ({fmt(ci[0])}–{fmt(ci[1])})" if ci else "") + " | "
            + (f"{fmt(cc[0])}–{fmt(cc[1])}" if cc else "–") + f" | {fmt(s['precision_lenient'])} | {fmt(s['recall'])} | "
            f"{s['false_errors']}/{s['correct']} = {fmt(s['false_error_rate'], nd=2)}% | "
            f"{fmt(s['correct_verdict_accuracy'])} | {fmt(s['coverage'])} | "
            f"{fmt(s['gate_rejected'])} / {fmt(s['word_match_rejected'])} |")
    return "\n".join(lines) + "\n"


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("so"); a.add_argument("dirs", nargs="+"); a.add_argument("--out", required=True)
    args = ap.parse_args()
    md = []
    full = {}
    for d in args.dirs:
        items = read(Path(d) / "predictions.jsonl")
        rep = views(items)
        full[Path(d).name] = rep
        (Path(d) / "summary.json").write_text(json.dumps(rep, indent=2) + "\n")
        md.append(table(Path(d).name, rep))
    Path(args.out).write_text("\n".join(md))
    print("\n".join(md))


if __name__ == "__main__":
    main()
