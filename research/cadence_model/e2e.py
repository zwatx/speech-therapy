"""End-to-end evaluation of a bundle through Analyzer.analyze (same code path as the service).

    python -m cadence_model.e2e BUNDLE OUT.json [--jibo-split inner] [--jibo-only]

Reports, per benchmark: coverage, error-verdict precision/recall, correct-verdict accuracy,
named-substitute identity precision (SSD: SLT secondary score >= 4), and the share of
wrong-prompt and nonspeech inputs that receive any error verdict.
"""
import io
import json
from pathlib import Path
import random
import sys

import numpy as np
from scipy.io import wavfile

from .analyzer import Analyzer
from .lexicon import pronunciations
from .match import shuffled
from .phones import CONSONANTS

ERR = ("substitution", "omission", "distortion")


def wav(x):
    buf = io.BytesIO()
    wavfile.write(buf, 16000, (np.clip(x, -1, 1) * 32767).astype(np.int16))
    return buf.getvalue()


def summarize(items):
    """items: list of (truth_is_error or None, verdict)."""
    n = len(items)
    err = [v in ERR for _, v in items]
    ok = [v == "correct" for _, v in items]
    y = [t for t, _ in items]
    tp = sum(e and t for e, t in zip(err, y))
    return {"targets": n, "errors": int(sum(y)), "error_verdicts": int(sum(err)),
            "error_precision": round(tp / sum(err), 4) if sum(err) else None,
            "error_recall": round(tp / max(sum(y), 1), 4),
            "false_alarm_rate": round(sum(e and not t for e, t in zip(err, y)) / max(n - sum(y), 1), 4),
            "correct_verdicts": int(sum(ok)),
            "correct_verdict_accuracy": round(sum(o and not t for o, t in zip(ok, y)) / sum(ok), 4) if sum(ok) else None,
            "coverage": round((sum(err) + sum(ok)) / max(n, 1), 4)}


def main():
    from .gates import esc_clips, practice_prompts
    from .jibo import load_audio, load_manifest
    from .infer import CACHE
    from .secondary import secondary_means
    from .ultrasuite import read_segment, ssd_rows
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("bundle"); ap.add_argument("out", type=Path)
    ap.add_argument("--jibo-split", default="dev", choices=["dev", "inner"],
                    help="phase 2: 'inner' gives the typical-speech false-error proxy without reading DEV")
    ap.add_argument("--jibo-only", action="store_true")
    a = ap.parse_args()
    bundle, out = a.bundle, a.out
    an = Analyzer(bundle)
    rng = random.Random(17)
    report = {"model_version": an.model_version, "jibo_split": a.jibo_split}
    if a.jibo_split == "dev":
        import datetime
        from .infer import DEV_LOOKS
        with DEV_LOOKS.open("a") as f:
            f.write(json.dumps({"time": datetime.datetime.now().isoformat(timespec="seconds"), "model": bundle,
                                "view": "clean", "purpose": "phase2 e2e guard"}) + "\n")

    # JIBO DEV (true prompts; targets = content-word consonants)
    split = a.jibo_split
    rows = [r for r in load_manifest(CACHE / f"{split}.jsonl") if r.get("canonical") and len(r["canonical"]) <= 12
            and any(not t["function_word"] for t in r["targets"])]
    audio = load_audio(CACHE / f"{split}-audio.npz")
    items, wrong, item_phones = [], [], []
    sh = shuffled([r["canonical"] for r in rows], [" ".join(r["words"]) for r in rows], rng)
    for r, j in zip(rows, sh):
        tg = [t for t in r["targets"] if not t["function_word"]]
        res = an.analyze(wav(audio[r["id"]]), {"word": " ".join(r["words"]), "pronunciation": r["canonical"],
                                               "targets": [{"index": t["index"], "phone": t["phone"]} for t in tg]})
        for t, v in zip(tg, res["targets"]):
            items.append((t["label"] != "correct", v["verdict"]))
            item_phones.append(t["phone"])
        if j is not None:
            o = rows[j]
            cons = [i for i, p in enumerate(o["canonical"]) if p in CONSONANTS]
            i = rng.choice(cons)
            res = an.analyze(wav(audio[r["id"]]), {"word": " ".join(o["words"]), "pronunciation": o["canonical"],
                                                   "targets": [{"index": i, "phone": o["canonical"][i]}]})
            wrong.append(res["targets"][0]["verdict"])
    report["jibo_dev"] = {"clips": len(rows), **summarize(items)}
    report["jibo_dev_per_class"] = {}
    from .p2eval import GROUPS
    for g, phones in GROUPS.items():
        sub = [(t, v) for (t, v), ph in zip(items, item_phones) if ph in phones]
        report["jibo_dev_per_class"][g] = summarize(sub)
    report["jibo_dev_wrong_prompt"] = {"n": len(wrong), "error_verdict_rate": round(np.mean([v in ERR for v in wrong]), 4),
                                       "any_verdict_rate": round(np.mean([v != "unsure" for v in wrong]), 4)}
    print(json.dumps(report, indent=1), flush=True)
    if a.jibo_only:
        out.write_text(json.dumps(report, indent=2) + "\n")
        return

    # UltraSuite SSD
    sec = secondary_means()
    ssd = ssd_rows()
    segs = [read_segment(r["audio"], r["start"], r["end"]) for r in ssd]
    per_class = {"velar_KG": [], "rhotic_R": []}
    named = {"fronting": [], "gliding": []}
    wrong = []
    sh = shuffled([r["pron"] for r in ssd], [r["word"] for r in ssd], rng)
    for r, x, j in zip(ssd, segs, sh):
        res = an.analyze(wav(x), {"word": r["word"], "pronunciation": r["pron"],
                                  "targets": [{"index": r["target_index"], "phone": r["target_phone"]}]})
        v = res["targets"][0]
        if r["label"] != "ambiguous":
            per_class["velar_KG" if r["target_phone"] in ("K", "G") else "rhotic_R"].append((r["label"] == "error", v["verdict"]))
        if v.get("pattern") in named:
            s = sec.get((r["corpus"], r["utt"], r["word"].lower(), r["target_phone"]))
            named[v["pattern"]].append({"secondary": s, "label": r["label"]})
        if j is not None:
            o = ssd[j]
            res = an.analyze(wav(x), {"word": o["word"], "pronunciation": o["pron"],
                                      "targets": [{"index": o["target_index"], "phone": o["target_phone"]}]})
            wrong.append(res["targets"][0]["verdict"])
    for k, v in per_class.items():
        report[f"ssd_{k}"] = summarize(v)
    report["ssd_named_identity"] = {
        k: {"named": len(v), "secondary_ge4": sum(1 for e in v if e["secondary"] is not None and e["secondary"] >= 4),
            "identity_precision": round(np.mean([e["secondary"] is not None and e["secondary"] >= 4 for e in v]), 4) if v else None,
            "label_error_share": round(np.mean([e["label"] == "error" for e in v]), 4) if v else None}
        for k, v in named.items()}
    report["ssd_wrong_prompt"] = {"n": len(wrong), "error_verdict_rate": round(np.mean([v in ERR for v in wrong]), 4),
                                  "any_verdict_rate": round(np.mean([v != "unsure" for v in wrong]), 4)}
    # ESC-50 nonspeech with practice prompts
    prompts = practice_prompts()
    esc = []
    for name, x in esc_clips():
        word = prompts[rng.randrange(len(prompts))]
        pron = list(pronunciations(word)[0])
        cons = [i for i, p in enumerate(pron) if p in CONSONANTS]
        i = rng.choice(cons)
        res = an.analyze(wav(x), {"word": word, "pronunciation": pron, "targets": [{"index": i, "phone": pron[i]}]})
        esc.append(res["targets"][0]["verdict"])
    report["esc50"] = {"n": len(esc), "error_verdict_rate": round(np.mean([v in ERR for v in esc]), 4),
                       "any_verdict_rate": round(np.mean([v != "unsure" for v in esc]), 4)}
    out.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=1))


if __name__ == "__main__":
    main()
