"""Phase-4 acceptance tables from traces (``p4trace``) under a bundle's scorer and thresholds.

    python -m cadence_model.p4eval TRACE.jsonl [...] --bundle B [--out OUT.json] [--phones L,TH,...]

Per expected phone and per set:
* correct-acceptance  = P(clear | truth correct), counting gate and word-match rejections as not clear;
* unsure              = 1 - acceptance on correct targets (the app shows a neutral "not clear yet");
* false-clear         = P(clear | truth error) (rated sets only).
The loss stage of each correct-but-not-clear target is attributed in service order:
gate -> word match -> scorer (P(error) >= class clear threshold).
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path

import numpy as np

WEAK = ["L", "TH", "DH", "CH", "SH", "ZH", "T"]


def read(p):
    return [json.loads(l) for l in Path(p).read_text().splitlines() if l]


def predict_fast(model, X):
    """Vectorized equivalent of gbdt_json.predict (batch evaluation only; the service keeps
    the reference implementation)."""
    X = np.atleast_2d(np.asarray(X, dtype=np.float64))
    out = np.full(len(X), model["baseline"])
    rows = np.arange(len(X))
    for t in model["trees"]:
        feat, thr = np.asarray(t["feature"]), np.asarray(t["threshold"])
        left, right = np.asarray(t["left"]), np.asarray(t["right"])
        leaf, val, ml = np.asarray(t["leaf"]), np.asarray(t["value"]), np.asarray(t["missing_left"])
        k = np.zeros(len(X), dtype=np.int64)
        active = ~leaf[k]
        while active.any():
            ka = k[active]
            x = X[rows[active], feat[ka]]
            go_left = np.where(np.isnan(x), ml[ka], x <= thr[ka])
            k[active] = np.where(go_left, left[ka], right[ka])
            active = ~leaf[k]
        out += val[k]
    return 1 / (1 + np.exp(-out))


class Decider:
    """Scorer + gates of a bundle (or explicit overrides) applied to traced features."""

    def __init__(self, bundle, scorer=None, gates=None):
        bundle = Path(bundle)
        self.scorer = scorer or json.loads((bundle / "scorer.json").read_text())
        self.gates = gates or json.loads((bundle / "gates.json").read_text())

    def p_error(self, rows):
        from .mdd import matrix
        feats = [r["feats"] for r in rows]
        idx = [k for k, f in enumerate(feats) if f is not None]
        p = np.full(len(rows), np.nan)
        if not idx:
            return p
        X = matrix([feats[k] for k in idx])
        s = self.scorer
        if s.get("kind") == "gbdt":
            p[idx] = predict_fast(s["gbdt"], X)
        else:
            z = s["bias"] + ((X - np.asarray(s["mean"])) / np.asarray(s["scale"])) @ np.asarray(s["coef"])
            p[idx] = 1 / (1 + np.exp(-z))
        return p

    def t_ok(self, phone):
        for c in self.scorer["classes"].values():
            if phone in c["phones"] and c.get("threshold_correct") is not None:
                return c["threshold_correct"]
        return self.scorer["threshold_correct"]

    def wm_threshold(self, phone):
        m = self.gates["word_match"]
        return m.get("threshold_by_phone", {}).get(phone, m["threshold"])

    def stages(self, rows, p=None):
        """'gate' | 'wordmatch' | 'scorer' | 'clear' per row."""
        p = self.p_error(rows) if p is None else p
        out = []
        for r, pe in zip(rows, p):
            if r["gate"] is not None:
                out.append("gate")
            elif r["wm"] < self.wm_threshold(r["expected"]):
                out.append("wordmatch")
            elif np.isnan(pe) or pe >= self.t_ok(r["expected"]):
                out.append("scorer")
            else:
                out.append("clear")
        return out, p


def table(rows, stages, key=lambda r: r["expected"]):
    agg = defaultdict(lambda: {"ok": defaultdict(int), "bad": defaultdict(int)})
    for r, st in zip(rows, stages):
        side = "ok" if r["truth"] == "correct" else "bad" if r["truth"] in ("error", "substitution", "omission",
                                                                               "distortion") else None
        if side:
            agg[key(r)][side][st] += 1
    out = {}
    for k, d in agg.items():
        no, nb = sum(d["ok"].values()), sum(d["bad"].values())
        out[k] = {"n_correct": no, "accept": round(d["ok"]["clear"] / no, 4) if no else None,
                  "unsure": round(1 - d["ok"]["clear"] / no, 4) if no else None,
                  "lost_gate": round(d["ok"]["gate"] / no, 4) if no else None,
                  "lost_wordmatch": round(d["ok"]["wordmatch"] / no, 4) if no else None,
                  "lost_scorer": round(d["ok"]["scorer"] / no, 4) if no else None,
                  "n_error": nb, "false_clear": round(d["bad"]["clear"] / nb, 4) if nb else None,
                  "false_clear_n": d["bad"]["clear"]}
    return out


def fmt(tab, phones=None, title=""):
    lines = [f"### {title}", "", "| phone | n correct | clear | gate loss | word-match loss | scorer loss | n error | false clear |",
             "|---|---:|---:|---:|---:|---:|---:|---:|"]
    keys = phones or sorted(tab)
    pct = lambda v: "–" if v is None else f"{100 * v:.1f}%"
    for k in keys:
        if k not in tab:
            continue
        t = tab[k]
        lines.append(f"| {k} | {t['n_correct']} | {pct(t['accept'])} | {pct(t['lost_gate'])} | "
                     f"{pct(t['lost_wordmatch'])} | {pct(t['lost_scorer'])} | {t['n_error']} | "
                     f"{pct(t['false_clear'])} ({t['false_clear_n']}) |")
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("traces", nargs="+")
    ap.add_argument("--bundle", required=True)
    ap.add_argument("--by", default="set", choices=["set", "all"])
    ap.add_argument("--out")
    a = ap.parse_args()
    d = Decider(a.bundle)
    rows = [r for t in a.traces for r in read(t)]
    st, _ = d.stages(rows)
    res = {}
    groups = sorted({r["set"] for r in rows}) if a.by == "set" else ["all"]
    for g in groups:
        sel = [k for k, r in enumerate(rows) if a.by == "all" or r["set"] == g]
        res[g] = table([rows[k] for k in sel], [st[k] for k in sel])
        print(fmt(res[g], WEAK + sorted(set(res[g]) - set(WEAK)), g), "\n")
    if a.out:
        Path(a.out).write_text(json.dumps(res, indent=1) + "\n")


if __name__ == "__main__":
    main()
