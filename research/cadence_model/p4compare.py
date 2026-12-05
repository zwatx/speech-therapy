"""Phase-4 before/after tables on the diagnostic views.

    python -m cadence_model.p4compare --trace-dir DIR --bundle NAME=BUNDLE[:OOF.jsonl] ... [--out OUT.md]

Views (speaker halves from ``p4data.halves``, fixed before any phase-4 model output):
  child CAL (4-5 y, rated; out-of-fold scorer probabilities from OOF.jsonl when given, since CAL is
  scorer-fit data), child SO-B (6-12, rated, held out), child UXTD eval half ages 6-12 (typical,
  canonical proxy), adult SO eval half (rated, Mandarin L1), adult ARCTIC (native, automatic labels),
  TTS app clips (proxy). Each trace dir must hold <set>-trace.jsonl from the bundle's recognizer.
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path

import numpy as np

from .p4data import halves
from .p4eval import WEAK, Decider, read, table

ERRS = ("error", "substitution", "omission", "distortion")


def views(trace_dir):
    d = Path(trace_dir)
    out = {}
    if (d / "cal-trace.jsonl").exists():
        out["child CAL (OOF)"] = read(d / "cal-trace.jsonl")
    if (d / "so-child-trace.jsonl").exists():
        so = read(d / "so-child-trace.jsonl")
        out["child SO-B 6-12"] = [r for r in so if r["set"] == "so-child:B"]
        out["child SO-A 6-12"] = [r for r in so if r["set"] == "so-child:A"]
    if (d / "uxtd-trace.jsonl").exists():
        ux = read(d / "uxtd-trace.jsonl")
        side = halves({r["speaker"]: r["age"] for r in ux})
        out["child UXTD eval 6-12"] = [r for r in ux if side[r["speaker"]] == "eval" and 6 <= r["age"] < 13]
    if (d / "so-adult-trace.jsonl").exists():
        sa = read(d / "so-adult-trace.jsonl")
        side = halves({r["speaker"]: r["age"] for r in sa})
        out["adult SO eval"] = [r for r in sa if side[r["speaker"]] == "eval"]
    if (d / "arctic-trace.jsonl").exists():
        out["adult ARCTIC"] = read(d / "arctic-trace.jsonl")
    if (d / "tts-trace.jsonl").exists():
        out["TTS app clips"] = read(d / "tts-trace.jsonl")
    if (d / "test-trace.jsonl").exists():  # phase-2 TalkBank TEST, read once at the final check
        te = read(d / "test-trace.jsonl")
        out["child TEST (final check)"] = te
        for corpus in sorted({r["set"] for r in te}):
            out[f"child TEST {corpus.split(':', 1)[1]}"] = [r for r in te if r["set"] == corpus]
    return out


def evaluate(bundle, rows, oof=None):
    dec = Decider(bundle)
    p = dec.p_error(rows)
    if oof is not None:
        p = np.array([oof.get((r["id"], r["index"]), pp) for r, pp in zip(rows, p)])
    st, _ = dec.stages(rows, p)
    return table(rows, st), table(rows, st, key=lambda r: "ALL")["ALL"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bundle", action="append", required=True, help="NAME=BUNDLE_DIR[:OOF.jsonl][@TRACE_DIR]")
    ap.add_argument("--trace-dir", required=True, help="default trace dir")
    ap.add_argument("--phones", default=",".join(WEAK))
    ap.add_argument("--out")
    ap.add_argument("--json")
    a = ap.parse_args()
    phones = a.phones.split(",")
    specs = []
    for spec in a.bundle:
        name, rest = spec.split("=", 1)
        tdir = a.trace_dir
        if "@" in rest:
            rest, tdir = rest.split("@", 1)
        bdir, oofp = (rest.split(":", 1) + [None])[:2]
        oof = None
        if oofp:
            oof = {(o["id"], o["index"]): o["p"] for o in read(oofp) if o["src"] == "cal"}
        specs.append((name, bdir, oof, tdir))
    cache = {}
    res = defaultdict(dict)
    for name, bdir, oof, tdir in specs:
        if tdir not in cache:
            cache[tdir] = views(tdir)
        for v, rows in cache[tdir].items():
            res[v][name] = evaluate(bdir, rows, oof if v.startswith("child CAL") else None)
    pct = lambda x: "–" if x is None else f"{100 * x:.1f}"
    lines = ["Correct-acceptance % (clear | correct) / false-clear % (clear | error, rated sets only) / "
             "unsure = 100 - acceptance. n = correct targets (errors).", ""]
    names = [s[0] for s in specs]
    for v in res:
        lines += [f"### {v}", "", "| phone | n | " + " | ".join(f"{n} accept | {n} false-clear" for n in names) + " |",
                  "|---|---:|" + "---:|" * (2 * len(names))]
        for p in phones + ["ALL"]:
            cells = []
            n = None
            for nm in names:
                tab, allrow = res[v][nm]
                t = allrow if p == "ALL" else tab.get(p)
                if t is None:
                    cells += ["–", "–"]
                    continue
                n = f"{t['n_correct']} ({t['n_error']})"
                cells += [pct(t["accept"]), pct(t["false_clear"]) + (f" ({t['false_clear_n']})" if t["n_error"] else "")]
            lines.append(f"| {p} | {n or '–'} | " + " | ".join(cells) + " |")
        lines.append("")
    text = "\n".join(lines)
    print(text)
    if a.out:
        Path(a.out).write_text(text + "\n")
    if a.json:
        Path(a.json).write_text(json.dumps({v: {n: {"phones": r[0], "all": r[1]} for n, r in d.items()}
                                            for v, d in res.items()}, indent=1) + "\n")


if __name__ == "__main__":
    main()
