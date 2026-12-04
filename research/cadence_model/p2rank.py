"""Candidate summary for recognizer selection (CAL + JIBO inner; no DEV/TEST).

    python -m cadence_model.p2rank NAME [NAME ...]   (phase2/eval/NAME/)
"""
import json
import sys
from pathlib import Path

E = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/phase2/eval"


def main():
    print("| candidate | inner PER | CAL actual PER | CAL AUC | classes with error verdicts | CAL flagged | CAL precision | CAL recall | cross-half P / R |")
    print("|---|---:|---:|---:|---|---:|---:|---:|---|")
    for name in sys.argv[1:]:
        d = E / name
        inner = json.loads((d / "inner-clean-per.json").read_text()) if (d / "inner-clean-per.json").exists() else {}
        per = json.loads((d / "cal-per.json").read_text())["all"]["actual_per"]
        op = json.loads((d / "op-gbdt-cal-s88/operating.json").read_text())
        on = [g for g, c in op["classes"].items() if c["threshold_error"] is not None]
        fl = sum(op["classes"][g]["cal"]["flagged"] for g in on)
        tp = sum(round(op["classes"][g]["cal"]["precision"] * op["classes"][g]["cal"]["flagged"]) for g in on)
        errs = sum(c["cal"]["errors"] for c in op["classes"].values())
        cr = op["cal_cross_estimate"]
        cfl = sum(cr[g]["flagged"] for g in on)
        ctp = sum(round((cr[g]["precision"] or 0) * cr[g]["flagged"]) for g in on)
        cerr = sum(round(cr[g]["flagged"] * (cr[g]["precision"] or 0) / cr[g]["recall"]) if cr[g]["recall"] else 0 for g in on)
        print(f"| {name} | {inner.get('per', float('nan')):.4f} | {per:.4f} | {op['auc']['cal']:.4f} | {', '.join(on)} | {fl} | "
              f"{tp / fl if fl else 0:.3f} | {tp / errs:.3f} | {ctp / cfl if cfl else 0:.3f} / {ctp / (2 * errs):.3f} |")


if __name__ == "__main__":
    main()
