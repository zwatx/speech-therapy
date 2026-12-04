"""Collect eval/<name>/ metrics into markdown tables.

    python -m cadence_model.summarize NAME [NAME ...]
"""
import json
from pathlib import Path
import sys

EVAL = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model/eval"


def load(path):
    return json.loads(path.read_text()) if path.exists() else None


def pct(v):
    return "–" if v is None else f"{100 * v:.2f}%"


def main(names):
    print("| model | inner PER | DEV PER clean | DEV DLIVING-10 | DEV PCAFETER-10 | DEV cons. sub+del |")
    print("|---|---:|---:|---:|---:|---:|")
    for n in names:
        e = EVAL / n
        inner = load(e / "inner-clean-per.json")
        dev = {v: load(e / f"dev-{v}-per.json") for v in ("clean", "DLIVING-10", "PCAFETER-10")}
        print(f"| {n} | {pct(inner and inner['per'])} | " + " | ".join(pct(d and d["per"]) for d in dev.values())
              + f" | {pct(dev['clean'] and dev['clean']['consonant_sub_del_rate'])} |")
    print()
    print("| model | method | inner OOF AUC | DEV AUC | DEV AP | DEV P/R @maxF1(inner) | 3-way coverage | error prec. | error recall | correct-verdict acc. | subst. acc. | SSD K/G AUC | SSD R AUC |")
    print("|---|---|---:|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|")
    for n in names:
        m = load(EVAL / n / "mdd/mdd.json")
        if not m:
            continue
        for key in ("gop", "logreg", "logreg+sim", "gbdt", "gbdt+sim"):
            r = m["content"].get(key)
            if not r:
                continue
            d = r["dev_max_f1_threshold"]
            t = r["three_way_dev"]
            ssd = r.get("ssd", {})
            print(f"| {n} | {key} | {r['inner_auc']:.3f} | {d['auc']:.3f} | {d['ap']:.3f} | "
                  f"{d['precision']:.2f}/{d['recall']:.2f} | {t['coverage']:.2f} | {t['error_precision']} | "
                  f"{t['error_recall']} | {t['correct_verdict_accuracy']} | {t.get('substitute_accuracy')} | "
                  f"{ssd.get('velar_KG', {}).get('auc')} | {ssd.get('rhotic_R', {}).get('auc')} |")


if __name__ == "__main__":
    main(sys.argv[1:])
