"""Broad PER and per-consonant substitution+deletion rates from saved hypotheses.

    python -m cadence_model.eval_per HYPS.json SPLIT OUT.json
"""
from collections import Counter
import json
from pathlib import Path
import sys

from .decode import per
from .jibo import load_manifest
from .lexicon import align
from .phones import CONSONANTS, broad

CACHE = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model/cache"


def per_metrics(rows, hyps):
    refs = [r["phones"] for r in rows]
    hs = [hyps[r["id"]]["phones"] for r in rows]
    refs_b = [[broad(p) for p in x] for x in refs]
    hs_b = [[broad(p) for p in x] for x in hs]
    total, errs, ins = Counter(), Counter(), Counter()
    for ref, hyp in zip(refs_b, hs_b):
        pairs, _ = align(ref, hyp)
        for ri, hi in pairs:
            if ri is None:
                ins[hyp[hi]] += 1
                continue
            total[ref[ri]] += 1
            if hi is None or hyp[hi] != ref[ri]:
                errs[ref[ri]] += 1
    cons = {c: {"refs": total[c], "sub_del": errs[c],
                "rate": round(errs[c] / total[c], 4) if total[c] else None, "insertions": ins[c]}
            for c in CONSONANTS if c != "DX"}
    cons_total = sum(total[c] for c in CONSONANTS)
    cons_err = sum(errs[c] for c in CONSONANTS)
    by_task = {}
    for task in sorted({r["task"] for r in rows if "task" in r}):
        idx = [i for i, r in enumerate(rows) if r.get("task") == task]
        by_task[task] = round(per([refs[i] for i in idx], [hs[i] for i in idx]), 4)
    return {"clips": len(rows), "per": round(per(refs, hs), 4),
            "consonant_sub_del_rate": round(cons_err / cons_total, 4),
            "per_by_task": by_task, "consonants": cons}


def main():
    hyps = json.loads(Path(sys.argv[1]).read_text())
    rows = load_manifest(CACHE / f"{sys.argv[2]}.jsonl")
    result = per_metrics(rows, hyps)
    Path(sys.argv[3]).write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps({k: v for k, v in result.items() if k != "consonants"}))


if __name__ == "__main__":
    main()
