"""Side-by-side markdown table of p2eval e2e reports.

    python -m cadence_model.p2compare NAME=path/e2e.json [NAME=path/e2e.json ...] [--corpus preston]
"""
import json
import sys

from .p2eval import GROUPS


def fmt(v, pct=True):
    if v is None:
        return "–"
    return f"{100 * v:.1f}" if pct else str(v)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    corpus = next((a.split("=", 1)[1] for a in sys.argv[1:] if a.startswith("--corpus=")), None)
    reps = [(a.split("=", 1)[0], json.load(open(a.split("=", 1)[1]))) for a in args]
    head = "| class | targets (errors) | " + " | ".join(
        f"{n} err. verdicts | {n} P | {n} R | {n} correct-acc | {n} coverage" for n, _ in reps) + " |"
    print(head)
    print("|" + "---|" * (2 + 5 * len(reps)))
    for key in ["all"] + [f"group:{g}" for g in GROUPS]:
        k = key if corpus is None else (f"corpus:{corpus}" if key == "all" else f"{key}:{corpus}")
        first = reps[0][1][k]
        cells = [key.replace("group:", ""), f"{first['targets']} ({first['errors']})"]
        for _, r in reps:
            s = r[k]
            cells += [str(s["error_verdicts"]), fmt(s["error_precision"]), fmt(s["error_recall"]),
                      fmt(s["correct_verdict_accuracy"]), fmt(s["coverage"])]
        print("| " + " | ".join(cells) + " |")
    for n, r in reps:
        w = r.get("wrong_prompt", {})
        print(f"\n{n}: gate-rejected {fmt(r['gate_rejected'])}%, word-match-rejected {fmt(r['word_match_rejected'])}%, "
              f"wrong-prompt error verdicts {w.get('error_verdicts')}/{w.get('n')} ({fmt(w.get('error_verdict_rate'))}%), "
              f"named {r['all']['named']} (identity precision {fmt(r['all']['named_identity_precision'])}%)")


if __name__ == "__main__":
    main()
