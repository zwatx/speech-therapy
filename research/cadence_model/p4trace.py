"""Phase-4 tracing: where does a correctly produced target lose its "clear" verdict?

    python -m cadence_model.p4trace lp SOURCE MODEL OUT.npz
    python -m cadence_model.p4trace trace SOURCE LP.npz OUT.jsonl [--bundle B]

SOURCE: a phase-4 set (tts, uxtd, so-adult, arctic), ``cal`` / ``test`` (phase-2 TalkBank caches,
truth through labels.truth), or ``so-child`` (phase-3 SpeechOcean children).

``trace`` writes one row per target with everything the service uses to decide, computed with
the same functions as ``Analyzer.analyze`` on the PCM16-quantized audio: the signal/speech gate
reason, the non-target word-match score, and the scorer features (GOP + free decoding). Scoring
and thresholds are applied later (``p4eval``), so any scorer/threshold set can be replayed
without the recognizer. The gate models come from ``--bundle`` (default bundle-v3-positive).
"""
import argparse
import json
from multiprocessing import Pool
from pathlib import Path

import numpy as np

REPO = Path(__file__).resolve().parents[2]
DEFAULT_BUNDLE = REPO / "work/cadence-rebuild-20261204/model/bundle-v3-positive"


def load_source(name):
    """-> rows [{id, set, speaker, age, word, pronunciation, targets[{index, expected, truth}], ...}], audio."""
    if name in ("cal", "test"):
        from .labels import truth
        from .p2eval import eval_targets
        from .talkbank import load_cache
        raw, audio = load_cache(name)
        rows = []
        for r in raw:
            pron, tg = eval_targets(r)
            if not tg:
                continue
            targets = []
            for t, j in tg:
                v, heard = truth(r, t)
                targets.append({"index": j, "expected": t["expected"], "truth": v, "truth_heard": heard})
            rows.append({"id": r["id"], "set": f"{name}:{r['corpus']}", "speaker": r["speaker"],
                         "age": r.get("age"), "word": r["word"], "pronunciation": pron, "targets": targets})
        return rows, audio
    if name == "so-child":
        from .speechocean import load_so
        raw, audio = load_so()
        rows = [{"id": r["id"], "set": f"so-child:{r['so_split']}", "speaker": r["speaker"], "age": r["age"],
                 "word": r["word"], "pronunciation": r["pronunciation"],
                 "targets": [{"index": t["index"], "expected": t["expected"], "truth": t["truth"],
                              "rater_counts": t["rater_counts"]} for t in r["targets"]]} for r in raw]
        return rows, audio
    from .p4data import load
    return load(name)


def cmd_lp(source, model, out):
    from .infer import load_models, logprobs
    from .p2eval import quantize
    rows, audio = load_source(source)
    models = load_models(model)
    ids = [r["id"] for r in rows]
    lps = logprobs(models, [quantize(audio[i]) for i in ids])
    np.savez_compressed(out, **{i.replace(":", "__"): lp.astype(np.float16) for i, lp in zip(ids, lps)})
    print("saved", out, len(ids))


_AN = None
VOICING = False  # phase-4 TH/DH voicing tolerance (scorer flag dental_voicing_equiv)
FLAP = False  # phase-4 flap equivalence for intervocalic T (scorer flag flap_t_equiv)


def _init(bundle):
    global _AN
    from .p2eval import LiteAnalyzer
    _AN = LiteAnalyzer(bundle)


def trace_row(job):
    """Mirror Analyzer.analyze up to the scorer for every target of one word."""
    from .match import match_features, score as match_score
    from .p2eval import quantize
    from .quality import signal_quality
    from .score import free_decode, gop_features
    from .phones import CONSONANTS
    row, x, lp = job
    an, g = _AN, _AN.gates
    x = quantize(x)
    sq = signal_quality(x)
    reason = None
    if sq["duration_s"] > g["signal"]["max_duration_s"]:
        reason = "too_long"
    elif sq["duration_s"] < g["signal"]["min_duration_s"]:
        reason = "too_short"
    elif sq["clip_fraction"] > g["signal"]["max_clip_fraction"]:
        reason = "clipped"
    elif sq["level_dbfs"] < g["signal"]["min_level_dbfs"]:
        reason = "too_quiet"
    elif not an.speech_detected(None, lp):
        reason = "no_speech"
    elif sq["snr_db"] < g["signal"]["min_snr_db"]:
        reason = "noisy"
    pron = row["pronunciation"]
    idx = [t["index"] for t in row["targets"] if t["expected"] in CONSONANTS]
    feats = {}
    if idx:
        fs, _, _ = gop_features(lp, pron, idx, [0] * len(pron), flap=FLAP, voicing=VOICING)
        free, _ = free_decode(lp, pron, flap=FLAP, voicing=VOICING)
        for f in fs:
            fd = free[f["index"]]
            f.update(free_label=fd["label"], free_heard=fd["heard"], free_conf=fd["confidence"])
            feats[f["index"]] = f
    out = []
    for t in row["targets"]:
        wm = float(match_score(g["word_match"], match_features(lp, pron, [t["index"]]))[0])
        base = {k: row.get(k) for k in ("id", "set", "speaker", "age", "word")}
        out.append({**base, "pronunciation": pron, **{k: v for k, v in t.items()}, "gate": reason,
                    "snr_db": sq["snr_db"], "wm": wm, "feats": feats.get(t["index"])})
    return out


def cmd_trace(source, lp_path, out, bundle, workers=8):
    from .p2eval import load_lp
    rows, audio = load_source(source)
    lps = load_lp(lp_path)
    jobs = [(r, audio[r["id"]], lps[r["id"]]) for r in rows]
    n = 0
    with Pool(workers, initializer=_init, initargs=(str(bundle),)) as pool, open(out, "w") as f:
        for res in pool.imap(trace_row, jobs, chunksize=16):
            for item in res:
                f.write(json.dumps(item, default=float) + "\n")
                n += 1
    print("traced", n, out)


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("lp"); a.add_argument("source"); a.add_argument("model"); a.add_argument("out")
    b = sub.add_parser("trace"); b.add_argument("source"); b.add_argument("lp"); b.add_argument("out")
    b.add_argument("--bundle", default=str(DEFAULT_BUNDLE)); b.add_argument("--workers", type=int, default=8)
    a_ = ap.parse_args()
    if a_.cmd == "lp":
        cmd_lp(a_.source, a_.model, a_.out)
    else:
        cmd_trace(a_.source, a_.lp, a_.out, a_.bundle, a_.workers)


if __name__ == "__main__":
    main()
