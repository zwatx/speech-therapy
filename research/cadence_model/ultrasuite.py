"""UltraSuite helpers: SSD scored-target benchmark (eval only) and UXTD extra training manifest.

    python -m cadence_model.ultrasuite ssd-features MODEL OUT.jsonl
    python -m cadence_model.ultrasuite uxtd-manifest OUT.jsonl
"""
import argparse
import json
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.signal import resample_poly

from .phones import normalize_arpabet
from .score import gop_features, free_decode

MANIFESTS = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/data/manifests"
MARGIN = 0.15
# CMUdict-OOV SSD words, transcribed by hand in CMUdict style.
MANUAL = {"pram": "P R AE M".split(), "tigger": "T IH G ER".split(), "shroom": "SH R UW M".split(),
          "puppydog": "P AH P IY D AO G".split()}


def read_segment(path, start, end, margin=MARGIN):
    rate, x = wavfile.read(path)
    x = x.astype(np.float32) / (32768 if x.dtype == np.int16 else 1)
    if x.ndim > 1:
        x = x.mean(1)
    a = max(0, int((start - margin) * rate))
    b = min(len(x), int((end + margin) * rate))
    x = x[a:b]
    if rate != 16000:
        x = resample_poly(x, 320, 441).astype(np.float32) if rate == 22050 else \
            resample_poly(x, 16000, rate).astype(np.float32)
    return x


def target_index(pron, phone, position):
    hits = [i for i, p in enumerate(pron) if p == phone]
    if not hits:
        return None
    if position == "initial":
        return hits[0]
    if position == "final":
        return hits[-1]
    mid = [i for i in hits if 0 < i < len(pron) - 1]
    return (mid or hits)[0]


def ssd_rows():
    rows = []
    for line in (MANIFESTS / "ultrasuite_ssd_scored.jsonl").read_text().splitlines():
        r = json.loads(line)
        pron = r.get("pronunciations") or [MANUAL.get(r["word"])]
        if pron[0] is None:
            continue
        pron = [normalize_arpabet(p) for p in pron[0]]
        idx = target_index(pron, r["target_phone"], r["position"])
        if idx is None:
            continue
        m = r["mean_score"]
        label = "correct" if m >= 4 else "error" if m <= 2 else "ambiguous"
        rows.append({**r, "pron": pron, "target_index": idx, "label": label})
    return rows


def ssd_features(model_spec, out):
    from .infer import load_models, logprobs
    rows = ssd_rows()
    models = load_models(model_spec)
    samples = [read_segment(r["audio"], r["start"], r["end"]) for r in rows]
    lps = logprobs(models, samples)
    with Path(out).open("w") as stream:
        for r, x, lp in zip(rows, samples, lps):
            f, = gop_features(lp, r["pron"], [r["target_index"]], [0] * len(r["pron"]))[0]
            fd = free_decode(lp, r["pron"])[0][r["target_index"]]
            rec = {"id": r["utt"], "speaker": r["speaker"], "corpus": r["corpus"], "word": r["word"],
                   "label_ssd": r["label"], "mean_score": r["mean_score"], "function_word": False,
                   "label": "correct" if r["label"] == "correct" else "substitution",
                   "heard": None, "simulated": False, "task": "ssd", "free_label": fd["label"],
                   "free_heard": fd["heard"], "free_conf": fd["confidence"],
                   "duration_s": len(x) / 16000, **f}
            stream.write(json.dumps(rec, default=float) + "\n")
    print("ssd rows", len(rows))


def uxtd_manifest(out):
    n = 0
    with Path(out).open("w") as stream:
        for line in (MANIFESTS / "ultrasuite_uxtd_words.jsonl").read_text().splitlines():
            r = json.loads(line)
            pron = [normalize_arpabet(p) for p in r["pronunciations"][0]]
            stream.write(json.dumps({"id": f"uxtd:{r['utt']}:{r['word_index']}", "audio": r["audio"],
                                     "start": max(0.0, r["start"] - 0.1), "end": r["end"] + 0.1,
                                     "phones": pron, "speaker": r["speaker"]}) + "\n")
            n += 1
    print("uxtd rows", n)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["ssd-features", "uxtd-manifest"])
    ap.add_argument("args", nargs="+")
    a = ap.parse_args()
    if a.cmd == "ssd-features":
        ssd_features(a.args[0], a.args[1])
    else:
        uxtd_manifest(a.args[0])


if __name__ == "__main__":
    main()
